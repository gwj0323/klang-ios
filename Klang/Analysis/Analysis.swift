import Foundation
import AVFoundation
import Accelerate

// MARK: - 听歌报告

/// 从收听记录统计一段时间的听歌报告。对应安卓版 ListeningReport。
struct ListeningReport {
    var plays = 0
    var seconds: Int64 = 0
    var songs = 0
    var artists = 0
    var activeDays = 0
    var newSongs = 0
    var topSongs: [(Song, Int, Int64)] = []
    var topArtists: [(String, Int, Int64)] = []
    var hours = [Double](repeating: 0, count: 24)
    var busiestDay: (Date, Int64)?
    var lateNight: (Date, Song)?

    var isEmpty: Bool { plays == 0 }

    /// 收听最集中的三小时（起点）；没有数据时为 -1。
    func peakHour() -> Int {
        guard seconds > 0 else { return -1 }
        var best = 0
        var bestSum = -1.0
        for h in 0..<24 {
            let sum: Double = hours[h] + hours[(h + 1) % 24] + hours[(h + 2) % 24]
            if sum > bestSum { bestSum = sum; best = h }
        }
        return best
    }

    private static let separators = Rx(#"\s*(?:/|、|;|；|&|feat\.|ft\.)\s*"#, ignoreCase: true)

    static func splitArtists(_ artist: String) -> [String] {
        var seen = Set<String>()
        return separators.split(artist).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "未知歌手" && seen.insert($0).inserted }
    }

    /// 同一首歌：本地和云端的键不同，按“标题 + 歌手”合并。
    private static func songKey(_ s: Song) -> String {
        s.title.isBlank ? s.key : (s.title.trimmingCharacters(in: .whitespaces) + "\u{1}" + s.artist.trimmingCharacters(in: .whitespaces)).lowercased()
    }

    /// 统计 [from, to) 内的记录；all 用来判断哪些歌是第一次听。
    static func build(_ all: [PlayRecord], from: Date, to: Date) -> ListeningReport {
        let fromMs = Int64(from.timeIntervalSince1970 * 1000), toMs = Int64(to.timeIntervalSince1970 * 1000)
        let inRange = all.filter { $0.atMs >= fromMs && $0.atMs < toMs }
        var firstSeen: [String: Int64] = [:]
        for r in all.sorted(by: { $0.atMs < $1.atMs }) where firstSeen[songKey(r.song)] == nil { firstSeen[songKey(r.song)] = r.atMs }

        let grouped = Dictionary(grouping: inRange, by: { songKey($0.song) })
        let songs = grouped.values.map { g in (g.last!.song, g.count, g.reduce(Int64(0)) { $0 + $1.listenedMs } / 1000) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 > $1.2 }

        var artistMap: [String: (Int, Int64)] = [:]
        for r in inRange {
            for a in splitArtists(r.song.artist) {
                let v = artistMap[a] ?? (0, 0)
                artistMap[a] = (v.0 + 1, v.1 + r.listenedMs / 1000)
            }
        }
        let artists = artistMap.map { ($0.key, $0.value.0, $0.value.1) }.sorted { $0.2 != $1.2 ? $0.2 > $1.2 : $0.1 > $1.1 }

        var hours = [Double](repeating: 0, count: 24)
        var days: [Date: Int64] = [:]
        var late: (Date, Song)?
        var lateMinute = -1
        let cal = Calendar.current
        for r in inRange {
            let d = Date(timeIntervalSince1970: TimeInterval(r.atMs) / 1000)
            let h = cal.component(.hour, from: d)
            hours[h] += Double(r.listenedMs) / 1000
            days[cal.startOfDay(for: d), default: 0] += r.listenedMs / 1000
            if h < 5 {
                let m = h * 60 + cal.component(.minute, from: d)
                if m > lateMinute { lateMinute = m; late = (d, r.song) }
            }
        }
        var rep = ListeningReport()
        rep.plays = inRange.count
        rep.seconds = inRange.reduce(0) { $0 + $1.listenedMs } / 1000
        rep.songs = songs.count
        rep.artists = artistMap.count
        rep.activeDays = days.count
        rep.newSongs = songs.filter { (firstSeen[songKey($0.0)] ?? 0) >= fromMs }.count
        rep.topSongs = Array(songs.prefix(10))
        rep.topArtists = Array(artists.prefix(10))
        rep.hours = hours
        rep.busiestDay = days.max { $0.value < $1.value }.map { ($0.key, $0.value) }
        rep.lateNight = late
        return rep
    }
}

// MARK: - 无损真伪检测

/// 一次无损真伪检测的结果。
struct AuthResult {
    /// ok / lossy（有损转码）/ upsampled（升采样）/ padded（位深填充）
    var verdict: String
    var cutoffHz: Float
    var effectiveBits: Int
    var claimedBits: Int
    var sampleRate: Int
    var codec: String
    /// 平均频谱（dB），等间隔 0 ~ Nyquist，400 点
    var spectrumDb: [Float]
    var nyquistHz: Float

    var verdictText: String {
        switch verdict {
        case "lossy": return String(format: "疑似有损转码：%.1f kHz 以上被截断", cutoffHz / 1000)
        case "upsampled": return String(format: "疑似升采样：内容只到 %.1f kHz", cutoffHz / 1000)
        case "padded": return "疑似位深填充：实际只有 16 位"
        default: return "未发现异常"
        }
    }
}

/// 无损文件的真伪检测，算法与安卓版 / Windows 版相同：
/// 取 20% / 50% / 80% 处各 8 秒算平均频谱，找高频的“悬崖”；24 位文件再看最低 8 位是否恒为 0。检测是启发式的，只说“疑似”。
enum QualityAnalyzer {
    private static let n = 8192

    static func analyze(_ url: URL) async -> AuthResult? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let duration = try? await asset.load(.duration), duration.isNumeric else { return nil }
        let descs = (try? await track.load(.formatDescriptions)) ?? []
        guard let desc = descs.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else { return nil }
        let sr = Int(asbd.mSampleRate)
        guard sr > 0 else { return nil }
        let codec = fourCC(asbd.mFormatID)
        var claimedBits = Int(asbd.mBitsPerChannel)
        if claimedBits == 0 {
            // FLAC / ALAC 的位深在 magic cookie 里，这里按格式粗略判断
            claimedBits = (asbd.mFormatID == kAudioFormatFLAC || asbd.mFormatID == kAudioFormatAppleLossless) ? sourceBits(asbd) : 16
        }
        let durS = duration.seconds
        let starts = durS >= 30 ? [durS * 0.2, durS * 0.5, durS * 0.8] : [max(0, durS * 0.15)]

        return await Task.detached(priority: .userInitiated) { () -> AuthResult? in
            var window = [Float](repeating: 0, count: n)
            vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
            var power = [Double](repeating: 0, count: n / 2)
            var frames = 0
            var nonZero = 0, lowBitsZero = 0
            let log2n = vDSP_Length(log2(Double(n)))
            guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
            defer { vDSP_destroy_fftsetup(setup) }

            for s0 in starts where s0 + 1 <= durS {
                guard let reader = try? AVAssetReader(asset: asset) else { continue }
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
                ])
                guard reader.canAdd(out) else { continue }
                reader.add(out)
                let len = min(8.0, max(2.0, durS - s0 - 0.5))
                reader.timeRange = CMTimeRange(start: CMTime(seconds: s0, preferredTimescale: 1000), duration: CMTime(seconds: len, preferredTimescale: 1000))
                guard reader.startReading() else { continue }
                let need = Int(Double(sr) * len)
                var mono = [Float](repeating: 0, count: need)
                var got = 0
                let ch = max(1, Int(asbd.mChannelsPerFrame))
                while got < need, let buf = out.copyNextSampleBuffer() {
                    guard let block = CMSampleBufferGetDataBuffer(buf) else { continue }
                    var length = 0
                    var ptr: UnsafeMutablePointer<CChar>?
                    guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &ptr) == noErr, let ptr else { continue }
                    ptr.withMemoryRebound(to: Float.self, capacity: length / 4) { f in
                        let count = length / 4 / ch
                        var i = 0
                        while i < count && got < need {
                            var sum: Float = 0
                            for c in 0..<ch {
                                let v = f[i * ch + c]
                                sum += v
                                let q = Int64((v * 8_388_608).rounded())
                                if q != 0 { nonZero += 1; if q & 0xFF == 0 { lowBitsZero += 1 } }
                            }
                            mono[got] = sum / Float(ch)
                            got += 1
                            i += 1
                        }
                    }
                }
                reader.cancelReading()

                var re = [Float](repeating: 0, count: n / 2)
                var im = [Float](repeating: 0, count: n / 2)
                var frame = [Float](repeating: 0, count: n)
                var off = 0
                while off + n <= got {
                    var e: Float = 0
                    mono.withUnsafeBufferPointer { p in vDSP_svesq(p.baseAddress! + off, 1, &e, vDSP_Length(n)) }
                    if sqrt(e / Float(n)) >= 1e-4 {
                        mono.withUnsafeBufferPointer { p in vDSP_vmul(p.baseAddress! + off, 1, window, 1, &frame, 1, vDSP_Length(n)) }
                        re.withUnsafeMutableBufferPointer { rp in
                            im.withUnsafeMutableBufferPointer { ip in
                                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                                frame.withUnsafeBufferPointer { fp in
                                    fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2)) }
                                }
                                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                                for k in 1..<(n / 2) { power[k] += Double(rp[k] * rp[k] + ip[k] * ip[k]) }
                            }
                        }
                        frames += 1
                    }
                    off += n / 2
                }
            }
            guard frames >= 8 else { return nil }

            let nyq = Double(sr) / 2
            let binHz = Double(sr) / Double(n)
            var db = [Float](repeating: 0, count: n / 2)
            for k in 1..<(n / 2) { db[k] = Float(10 * log10(power[k] / Double(frames) + 1e-20)) }
            db[0] = db[1]
            let half = max(1, Int(125 / binHz))
            var sm = [Float](repeating: 0, count: n / 2)
            for k in 0..<(n / 2) {
                let a = max(0, k - half), b = min(n / 2 - 1, k + half)
                var acc: Double = 0
                for j in a...b { acc += Double(db[j]) }
                sm[k] = Float(acc / Double(b - a + 1))
            }
            func level(_ f0: Double, _ f1: Double) -> Float {
                let a = min(max(Int(f0 / binHz), 0), n / 2 - 1)
                let b = min(max(Int(f1 / binHz), a), n / 2 - 1)
                var acc: Double = 0
                for j in a...b { acc += Double(sm[j]) }
                return Float(acc / Double(b - a + 1))
            }
            let reference = level(200, 4000)
            let scanTo = min(nyq - 900, 23800)
            var bestF = 0.0
            var bestDrop: Float = 0
            var f = 12000.0
            while f <= scanTo {
                let drop = level(f - 800, f - 200) - level(f + 200, f + 800)
                if drop > bestDrop { bestDrop = drop; bestF = f }
                f += binHz * 2
            }
            let aboveMean = bestF > 0 ? level(bestF + 300, min(nyq - 100, bestF + 3000)) : 0
            let cliff = bestF > 0 && bestDrop >= 22 && aboveMean < reference - 50

            var bits = claimedBits
            if claimedBits > 16 && nonZero > 20000 && Double(lowBitsZero) >= Double(nonZero) * 0.999 { bits = 16 }

            var verdict = "ok"
            if cliff {
                if sr <= 48000 && bestF < nyq - 900 { verdict = "lossy" } else if sr >= 88200 && bestF < 24500 { verdict = "upsampled" }
            }
            if verdict == "ok" && bits == 16 && claimedBits > 16 { verdict = "padded" }

            let pts = 400
            let plot = (0..<pts).map { i in sm[min(n / 2 - 1, i * (n / 2) / pts)] }
            return AuthResult(verdict: verdict, cutoffHz: cliff ? Float(bestF) : 0, effectiveBits: bits, claimedBits: claimedBits,
                              sampleRate: sr, codec: codec, spectrumDb: plot, nyquistHz: Float(nyq))
        }.value
    }

    private static func sourceBits(_ asbd: AudioStreamBasicDescription) -> Int {
        // FLAC / ALAC：mFormatFlags 里带位深标记（kAppleLosslessFormatFlag_xxBitSourceData = 1/2/3/4）
        switch asbd.mFormatFlags {
        case 1: return 16
        case 2: return 20
        case 3: return 24
        case 4: return 32
        default: return 16
        }
    }

    static func fourCC(_ id: AudioFormatID) -> String {
        switch id {
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: return "AAC"
        case kAudioFormatLinearPCM: return "PCM"
        case kAudioFormatEnhancedAC3: return "E-AC-3"
        case kAudioFormatAC3: return "AC-3"
        case kAudioFormatOpus: return "Opus"
        default:
            let bytes = [UInt8((id >> 24) & 0xFF), UInt8((id >> 16) & 0xFF), UInt8((id >> 8) & 0xFF), UInt8(id & 0xFF)]
            return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces).uppercased() ?? "?"
        }
    }
}
