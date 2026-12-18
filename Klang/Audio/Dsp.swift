import Foundation
import AVFoundation
import MediaToolbox
import Observation

// MARK: - 双二阶滤波器

/// 双二阶 IIR 滤波器（Direct Form II Transposed，RBJ Audio EQ Cookbook），左右声道各一组延迟状态。对应安卓版 Biquad。
final class Biquad {
    private var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    private var z1L = 0.0, z2L = 0.0, z1R = 0.0, z2R = 0.0

    func reset() { z1L = 0; z2L = 0; z1R = 0; z2R = 0 }

    private func passThrough() { b0 = 1; b1 = 0; b2 = 0; a1 = 0; a2 = 0 }

    private func set(_ nb0: Double, _ nb1: Double, _ nb2: Double, _ a0: Double, _ na1: Double, _ na2: Double) {
        b0 = nb0 / a0; b1 = nb1 / a0; b2 = nb2 / a0; a1 = na1 / a0; a2 = na2 / a0
    }

    private func prep(_ fs: Double, _ freq: Double, _ q: Double) -> (Double, Double) {
        let fc = min(max(freq, 20), fs * 0.45)
        let w0 = 2 * Double.pi * fc / fs
        return (cos(w0), sin(w0) / (2 * max(0.1, q)))
    }

    @discardableResult
    func peaking(_ fs: Double, _ freq: Double, _ gainDb: Double, _ q: Double = 1.05) -> Biquad {
        if abs(gainDb) < 0.02 { passThrough(); return self }
        let a = pow(10, gainDb / 40)
        let (c, alpha) = prep(fs, freq, q)
        set(1 + alpha * a, -2 * c, 1 - alpha * a, 1 + alpha / a, -2 * c, 1 - alpha / a)
        return self
    }

    @discardableResult
    func lowShelf(_ fs: Double, _ freq: Double, _ gainDb: Double, _ q: Double = 0.707) -> Biquad {
        if abs(gainDb) < 0.02 { passThrough(); return self }
        let a = pow(10, gainDb / 40)
        let (c, alpha) = prep(fs, freq, q)
        let t = 2 * sqrt(a) * alpha
        set(a * ((a + 1) - (a - 1) * c + t), 2 * a * ((a - 1) - (a + 1) * c), a * ((a + 1) - (a - 1) * c - t),
            (a + 1) + (a - 1) * c + t, -2 * ((a - 1) + (a + 1) * c), (a + 1) + (a - 1) * c - t)
        return self
    }

    @discardableResult
    func highShelf(_ fs: Double, _ freq: Double, _ gainDb: Double, _ q: Double = 0.707) -> Biquad {
        if abs(gainDb) < 0.02 { passThrough(); return self }
        let a = pow(10, gainDb / 40)
        let (c, alpha) = prep(fs, freq, q)
        let t = 2 * sqrt(a) * alpha
        set(a * ((a + 1) + (a - 1) * c + t), -2 * a * ((a - 1) + (a + 1) * c), a * ((a + 1) + (a - 1) * c - t),
            (a + 1) - (a - 1) * c + t, 2 * ((a - 1) - (a + 1) * c), (a + 1) - (a - 1) * c - t)
        return self
    }

    @discardableResult
    func lowPass(_ fs: Double, _ freq: Double, _ q: Double = 0.707) -> Biquad {
        let (c, alpha) = prep(fs, freq, q)
        set((1 - c) / 2, 1 - c, (1 - c) / 2, 1 + alpha, -2 * c, 1 - alpha)
        return self
    }

    @discardableResult
    func highPass(_ fs: Double, _ freq: Double, _ q: Double = 0.707) -> Biquad {
        let (c, alpha) = prep(fs, freq, q)
        set((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + alpha, -2 * c, 1 - alpha)
        return self
    }

    @discardableResult
    func notch(_ fs: Double, _ freq: Double, _ q: Double = 2.2) -> Biquad {
        let (c, alpha) = prep(fs, freq, q)
        set(1, -2 * c, 1, 1 + alpha, -2 * c, 1 - alpha)
        return self
    }

    @inline(__always) func left(_ x: Float) -> Float {
        let xd = Double(x)
        let y = b0 * xd + z1L
        z1L = b1 * xd - a1 * y + z2L
        z2L = b2 * xd - a2 * y
        return Float(y)
    }

    @inline(__always) func right(_ x: Float) -> Float {
        let xd = Double(x)
        let y = b0 * xd + z1R
        z1R = b1 * xd - a1 * y + z2R
        z2R = b2 * xd - a2 * y
        return Float(y)
    }
}

// MARK: - 耳机补偿（AutoEq）

struct EqFilterDef {
    enum Kind { case peaking, lowShelf, highShelf }
    var kind: Kind
    var freq: Double
    var gainDb: Double
    var q: Double
}

struct HeadphoneProfile: Identifiable {
    var id: String
    var name: String
    var category: String
    var preampDb: Double
    var description: String
    var filters: [EqFilterDef]
}

/// 内置 AutoEq 耳机补偿预设，数据与安卓版 / Windows 版一致。
enum AutoEq {
    private static func p(_ f: Double, _ g: Double, _ q: Double) -> EqFilterDef { EqFilterDef(kind: .peaking, freq: f, gainDb: g, q: q) }
    private static func ls(_ f: Double, _ g: Double, _ q: Double) -> EqFilterDef { EqFilterDef(kind: .lowShelf, freq: f, gainDb: g, q: q) }
    private static func hs(_ f: Double, _ g: Double, _ q: Double) -> EqFilterDef { EqFilterDef(kind: .highShelf, freq: f, gainDb: g, q: q) }

    static let profiles: [HeadphoneProfile] = [
        HeadphoneProfile(id: "bypass", name: "不使用", category: "直通", preampDb: 0, description: "不做耳机补偿", filters: []),
        HeadphoneProfile(id: "sony_wh1000xm5", name: "Sony WH-1000XM5", category: "头戴式", preampDb: -5.5, description: "压低 210Hz 附近，提升 1~3kHz 和 10kHz 以上",
                         filters: [p(75, -4.2, 0.70), p(210, -5.8, 1.10), p(1100, 2.8, 1.40), p(3200, 4.5, 1.60), p(6800, -3.2, 2.50), hs(10000, 3.0, 0.70)]),
        HeadphoneProfile(id: "sony_wh1000xm4", name: "Sony WH-1000XM4", category: "头戴式", preampDb: -5.9, description: "压低 200Hz 附近，提升 3kHz 人声区",
                         filters: [p(200, -6.2, 0.85), p(1200, 2.5, 1.50), p(3000, 4.8, 1.80), p(6500, -3.5, 3.00), hs(10000, 2.5, 0.70)]),
        HeadphoneProfile(id: "airpods_pro_2", name: "Apple AirPods Pro 2", category: "真无线", preampDb: -3.5, description: "压低 6kHz 齿音，略提升 3kHz 和高频",
                         filters: [p(240, -1.8, 1.20), p(1300, 1.5, 1.80), p(3100, 2.8, 1.60), p(6000, -3.2, 2.50), hs(10000, 2.5, 0.70)]),
        HeadphoneProfile(id: "airpods_max", name: "Apple AirPods Max", category: "头戴式", preampDb: -4.2, description: "补 3~4kHz 的凹陷，压低 180Hz 和 5.8kHz",
                         filters: [p(180, -2.2, 1.10), p(1400, 2.0, 1.40), p(3600, 3.8, 1.80), p(5800, -2.8, 2.80), hs(10000, 1.5, 0.70)]),
        HeadphoneProfile(id: "sennheiser_hd600", name: "Sennheiser HD 600", category: "开放式", preampDb: -5.0, description: "补 60Hz 以下的低频衰减，略提升高频",
                         filters: [ls(60, 5.5, 0.70), p(180, -1.5, 1.00), p(3200, -1.8, 2.20), p(5600, 1.5, 2.00), hs(11000, 2.0, 0.70)]),
        HeadphoneProfile(id: "sennheiser_hd650", name: "Sennheiser HD 650", category: "开放式", preampDb: -5.2, description: "补 60Hz 以下低频，提升 6kHz 和 10kHz 以上",
                         filters: [ls(60, 5.8, 0.70), p(220, -1.8, 1.10), p(3400, -1.5, 2.00), p(6000, 2.2, 1.80), hs(10000, 2.5, 0.70)]),
        HeadphoneProfile(id: "beyer_dt990", name: "Beyerdynamic DT 990 Pro", category: "开放式", preampDb: -4.8, description: "压低 8.5kHz 的尖峰，略补低频",
                         filters: [ls(60, 3.0, 0.70), p(200, -2.0, 1.00), p(4200, 2.5, 1.50), p(8500, -6.8, 3.20), hs(12000, -2.0, 0.70)]),
        HeadphoneProfile(id: "beyer_dt770", name: "Beyerdynamic DT 770 Pro", category: "头戴式", preampDb: -4.8, description: "压低 120~250Hz 和 8.6kHz，提升 3.8kHz",
                         filters: [p(120, -3.5, 1.20), p(250, -2.8, 1.40), p(3800, 3.2, 1.60), p(8600, -5.5, 3.00), hs(11000, -1.8, 0.70)]),
        HeadphoneProfile(id: "ath_m50x", name: "Audio-Technica ATH-M50x", category: "头戴式", preampDb: -4.5, description: "压低 150Hz 和 9.5kHz，提升 3.2kHz",
                         filters: [p(150, -3.8, 1.20), p(400, 1.5, 1.80), p(3200, 2.8, 1.50), p(9500, -4.5, 2.50)]),
    ]

    static func byId(_ id: String) -> HeadphoneProfile { profiles.first { $0.id == id } ?? profiles[0] }

    static func build(_ profile: HeadphoneProfile, _ fs: Double) -> [Biquad] {
        profile.filters.map { d in
            switch d.kind {
            case .lowShelf: return Biquad().lowShelf(fs, d.freq, d.gainDb, d.q)
            case .highShelf: return Biquad().highShelf(fs, d.freq, d.gainDb, d.q)
            case .peaking: return Biquad().peaking(fs, d.freq, d.gainDb, d.q)
            }
        }
    }
}

// MARK: - 参数

enum SpatialMode: String, Codable, CaseIterable {
    case off, stereo, atmos
    var label: String { switch self { case .off: return "关"; case .stereo: return "空间立体声"; case .atmos: return "全景声" } }
    var wet: Float { switch self { case .off: return 0; case .stereo: return 0.65; case .atmos: return 1 } }
}

/// 音效参数快照（界面改动后整份替换，音频线程只读）。
struct DspSettings: Codable, Equatable {
    var enabled = false
    var gainsDb: [Float] = [0, 0, 0, 0, 0]
    var headphone = "bypass"
    var spatial: SpatialMode = .off
    var spatialWidth: Float = 1.35
    var spatialHeight: Float = 0.65
    var vocalBalance: Float = 0
    var reverb: Float = 0
    var warmth: Float = 0

    static let bandLabels = ["60", "230", "910", "3.6k", "12k"]

    static let presets: [(String, [Float], Float)] = [
        ("默认原声", [0, 0, 0, 0, 0], 0),
        ("流行人声", [-2, 2.5, 5.5, 3, 1], 0.14),
        ("低音增强", [7.5, 4.5, -1.5, 1, 2], 0.10),
        ("清澈高音", [-2, -1, 1.5, 5, 7], 0.24),
        ("现场空间", [3, 1.5, -1, 2.5, 4.5], 0.38),
    ]
}

// MARK: - 音效链

/// 空间音频双耳渲染（M/S 去相关 + ITD/ILD + 8.6kHz 仰角陷波）。
private final class Spatializer {
    private var ringMid = [Float](repeating: 0, count: 8192)
    private var ringSide = [Float](repeating: 0, count: 8192)
    private var w = 0
    private var shadowL: Float = 0, shadowR: Float = 0
    private let notchL: Biquad, notchR: Biquad
    private var curWet: Float = 0
    var targetWet: Float = 0
    var width: Float = 1.35
    var height: Float = 0.65
    private let tap1: Int, tap2: Int, itd: Int

    init(_ fs: Double) {
        notchL = Biquad().notch(fs, 8600, 2.2)
        notchR = Biquad().notch(fs, 8600, 2.2)
        tap1 = Int((fs * 0.0015).rounded())
        tap2 = Int((fs * 0.0036).rounded())
        itd = max(1, Int((fs * 0.00025).rounded()))
    }

    func process(_ l: inout Float, _ r: inout Float) {
        curWet = abs(curWet - targetWet) > 0.0005 ? curWet + (targetWet - curWet) * 0.005 : targetWet
        if curWet <= 0.001 && targetWet <= 0.001 { return }
        let mid = (l + r) * 0.5
        let side = (l - r) * 0.5
        ringMid[w] = mid
        ringSide[w] = side
        let sL = ringSide[(w - tap1) & 8191]
        let sR = ringSide[(w - tap2) & 8191]
        let mCross = ringMid[(w - itd) & 8191]
        shadowL += 0.35 * (mCross - shadowL)
        shadowR += 0.35 * (mCross - shadowR)
        w = (w + 1) & 8191
        let wetL = (mid + shadowR * 0.22) + sL * width
        let wetR = (mid + shadowL * 0.22) - sR * width
        let nL = notchL.left(wetL)
        let nR = notchR.right(wetR)
        let eL = wetL * (1 - height * 0.5) + nL * (height * 0.5)
        let eR = wetR * (1 - height * 0.5) + nR * (height * 0.5)
        l = l * (1 - curWet) + eL * curWet
        r = r * (1 - curWet) + eR * curWet
    }
}

/// 音效链：耳机 AutoEq → 5 段均衡器 → 人声天平 → 空间音频 → 微混响 → 黑胶温暖度 → 软限幅。对应安卓版 KlangDsp。
final class KlangDsp {
    private let fs: Double
    private let eq = (0..<5).map { _ in Biquad() }
    private var headphone: [Biquad] = []
    private var preamp: Float = 1
    private let vocalLp: Biquad, vocalHp: Biquad
    private let spatial: Spatializer
    private var comb1: [Float], comb2: [Float], allpass: [Float]
    private var c1 = 0, c2 = 0, ap = 0
    private var crackle: Float = 0
    private var rng = SystemRandomNumberGenerator()
    private var s = DspSettings()

    init(_ fs: Double) {
        self.fs = fs
        vocalLp = Biquad().lowPass(fs, 145)
        vocalHp = Biquad().highPass(fs, 8200)
        spatial = Spatializer(fs)
        comb1 = [Float](repeating: 0, count: max(1, Int((1116 * fs / 44100).rounded())))
        comb2 = [Float](repeating: 0, count: max(1, Int((1356 * fs / 44100).rounded())))
        allpass = [Float](repeating: 0, count: max(1, Int((341 * fs / 44100).rounded())))
    }

    func apply(_ settings: DspSettings) {
        s = settings
        let g = settings.gainsDb.map { Double(min(12, max(-12, $0))) } + [0, 0, 0, 0, 0]
        eq[0].lowShelf(fs, 60, g[0], 0.75)
        eq[1].peaking(fs, 230, g[1], 1.05)
        eq[2].peaking(fs, 910, g[2], 1.05)
        eq[3].peaking(fs, 3600, g[3], 1.05)
        eq[4].highShelf(fs, 12000, g[4], 0.75)
        let hp = AutoEq.byId(settings.headphone)
        headphone = AutoEq.build(hp, fs)
        preamp = headphone.isEmpty ? 1 : Float(pow(10, hp.preampDb / 20))
        spatial.targetWet = settings.spatial.wet
        spatial.width = settings.spatialWidth
        spatial.height = settings.spatialHeight
    }

    /// 处理一帧立体声，原地改写。
    @inline(__always) func process(_ l: inout Float, _ r: inout Float) {
        if !headphone.isEmpty {
            l *= preamp; r *= preamp
            for f in headphone { l = f.left(l); r = f.right(r) }
        }
        for f in eq { l = f.left(l); r = f.right(r) }

        let vb = s.vocalBalance
        if abs(vb) > 0.02 {
            var mid = (l + r) * 0.5
            var side = (l - r) * 0.5
            let low = vocalLp.left(mid)
            let high = vocalHp.right(mid)
            let core = mid - low - high
            if vb < 0 {
                mid = low + high + core * max(0.08, 1 + vb * 0.85)
                side *= (1 - vb * 0.2)
            } else {
                mid = low + high + core * (1 + vb * 0.65)
                side *= max(0.15, 1 - vb * 0.75)
            }
            l = mid + side; r = mid - side
        }

        spatial.process(&l, &r)

        if s.reverb > 0.01 {
            let mono = (l + r) * 0.5
            let o1 = comb1[c1]; comb1[c1] = mono + o1 * 0.78; c1 = (c1 + 1) % comb1.count
            let o2 = comb2[c2]; comb2[c2] = mono + o2 * 0.75; c2 = (c2 + 1) % comb2.count
            let sum = (o1 + o2) * 0.5
            let apOut = allpass[ap]; allpass[ap] = sum + apOut * 0.5
            let rev = apOut - sum * 0.5
            ap = (ap + 1) % allpass.count
            let mix = min(0.5, s.reverb * 0.35)
            l += rev * mix; r += rev * mix
        }

        let wm = min(1, max(0, s.warmth))
        if wm > 0.02 {
            l += (0.12 * l * l - 0.04 * l * l * l) * wm
            r += (0.12 * r * r - 0.04 * r * r * r) * wm
            let hiss = (Float.random(in: -1...1, using: &rng)) * 0.0008 * wm
            crackle += 0.3 * (hiss - crackle)
            l += crackle; r += crackle
        }

        l = Self.softClip(l)
        r = Self.softClip(r)
    }

    /// 软限幅：|x| < 0.9 原样通过，超出部分平滑压到 1.0 以内。
    @inline(__always) static func softClip(_ x: Float) -> Float {
        let a = abs(x)
        if a <= 0.9 { return x }
        let over = (a - 0.9) / 0.1
        let y = 0.9 + 0.1 * (over / (1 + over))
        return x < 0 ? -y : y
    }
}

// MARK: - 线程间共享

/// 界面线程写、音频线程读的参数。每次改动版本号加一，音频线程发现版本变了才重建滤波器。
final class DspShared: @unchecked Sendable {
    static let shared = DspShared()
    private let lock = NSLock()
    private var _settings = DspSettings()
    private(set) var version = 0

    var settings: DspSettings {
        get { lock.withLock { _settings } }
        set { lock.withLock { _settings = newValue; version &+= 1 } }
    }

    /// 音频线程用：拿不到锁就先用旧参数，不阻塞。
    func trySnapshot() -> (DspSettings, Int)? {
        guard lock.try() else { return nil }
        defer { lock.unlock() }
        return (_settings, version)
    }
}

/// 音效设置（界面观察），对应安卓版 DspController。
@MainActor
@Observable
final class DspController {
    var settings: DspSettings {
        didSet {
            DspShared.shared.settings = settings
            if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: "dsp_settings") }
        }
    }

    init() {
        let s = UserDefaults.standard.data(forKey: "dsp_settings").flatMap { try? JSONDecoder().decode(DspSettings.self, from: $0) } ?? DspSettings()
        settings = s
        DspShared.shared.settings = s
    }

    func update(_ f: (inout DspSettings) -> Void) {
        var s = settings
        f(&s)
        settings = s
    }
}

// MARK: - 接到 AVPlayer 上

/// 音频线程上的状态（MTAudioProcessingTap 的 storage）。
private final class TapContext {
    var dsp: KlangDsp?
    var enabled = false
    var version = -1
    var sampleRate: Double = 44100
    var isFloat = false
    var interleaved = false
    var channels = 2
}

/// 用 MTAudioProcessingTap 把音效链插到 AVPlayerItem 的音频输出前。
/// 本地文件和普通 HTTP 音频都可以；音效关闭时直接放行，不改数据。
enum AudioTap {
    static func make() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(TapContext()).toOpaque()),
            init: { _, clientInfo, storageOut in
                storageOut.pointee = clientInfo
            },
            finalize: { tap in
                Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let ctx = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let f = format.pointee
                ctx.sampleRate = f.mSampleRate > 0 ? f.mSampleRate : 44100
                ctx.isFloat = (f.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && f.mBitsPerChannel == 32
                ctx.interleaved = (f.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
                ctx.channels = Int(f.mChannelsPerFrame)
                ctx.dsp = KlangDsp(ctx.sampleRate)
                ctx.version = -1
            },
            unprepare: { tap in
                let ctx = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                ctx.dsp = nil
            },
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut)
                guard status == noErr else { return }
                let ctx = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                guard ctx.isFloat, ctx.channels >= 1, let dsp = ctx.dsp else { return }
                let shared = DspShared.shared
                if shared.version != ctx.version, let (s, v) = shared.trySnapshot() {
                    dsp.apply(s)
                    ctx.version = v
                    ctx.enabled = s.enabled
                }
                guard ctx.enabled else { return }
                let abl = UnsafeMutableAudioBufferListPointer(bufferList)
                let n = Int(framesOut.pointee)
                if ctx.interleaved {
                    guard let p = abl.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
                    let ch = ctx.channels
                    for i in 0..<n {
                        var l = p[i * ch]
                        var r = ch > 1 ? p[i * ch + 1] : l
                        dsp.process(&l, &r)
                        p[i * ch] = l
                        if ch > 1 { p[i * ch + 1] = r }
                    }
                } else {
                    guard abl.count >= 1, let pl = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return }
                    let pr = abl.count > 1 ? abl[1].mData?.assumingMemoryBound(to: Float.self) : nil
                    for i in 0..<n {
                        var l = pl[i]
                        var r = pr?[i] ?? l
                        dsp.process(&l, &r)
                        pl[i] = pr == nil ? (l + r) * 0.5 : l
                        pr?[i] = r
                    }
                }
            }
        )
        var tap: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        return err == noErr ? tap : nil
    }

    /// 给播放项挂上音效（异步读出音轨后再挂，不耽误开始播放）。
    static func attach(to item: AVPlayerItem) {
        let asset = item.asset
        Task {
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let tap = make() else { return }
            let params = AVMutableAudioMixInputParameters(track: track)
            params.audioTapProcessor = tap
            let mix = AVMutableAudioMix()
            mix.inputParameters = [params]
            await MainActor.run { item.audioMix = mix }
        }
    }
}
