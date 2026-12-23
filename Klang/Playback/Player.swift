import AVFoundation
import MediaPlayer
import Observation
import UIKit

enum RepeatMode: String, Codable { case off, all, one }

/// 一个可播放的地址：远程地址需要的请求头一起带上。
struct ResolvedStream {
    var url: URL
    var headers: [String: String] = [:]
    /// 非空时边播边存到音频缓存（歌曲 + 音质）
    var cacheKey: String? = nil
}

/// 播放器：AVPlayer + 自己管理的播放队列。负责后台播放、锁屏 / 控制中心、耳机线控、
/// 打断恢复、拔耳机暂停、队列和进度的保存与恢复。对应安卓版 PlaybackService。
@MainActor
@Observable
final class Player {
    private(set) var queue: [Song] = []
    /// 当前歌曲在 queue 里的下标
    private(set) var index: Int = -1
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var durationMs: Int64 = 0
    private(set) var shuffle = false
    private(set) var repeatMode: RepeatMode = .off
    private(set) var speed: Float = 1
    /// 最近一次播放失败的说明（界面弹提示用，读完清空）
    var errorMessage: String?
    /// 私人 FM 模式：队列快播完时由外部补歌
    var fmActive = false

    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }
    /// 私人 FM 没有尽头：后面的歌还没取回来时也能点下一首
    var hasNext: Bool { fmActive || nextIndex(manual: true) != nil }
    /// 正在用的外接输出（AirPods、HomePod、电视等）的名字；用手机扬声器时为空
    private(set) var outputName: String?
    /// 队列已经放到头、在等补歌：歌一到就接着放
    @ObservationIgnored private var waitingForMore = false

    /// 由 AppModel 注入：把云端歌曲解析成真实地址
    @ObservationIgnored var resolver: ((Song) async -> ResolvedStream?)?
    /// 换歌时通知（加载歌词、记录收听）
    @ObservationIgnored var onSongChange: ((Song?, Song?, Int64) -> Void)?
    /// 队列播到最后一首时回调（自动续播、私人 FM 补歌）
    @ObservationIgnored var onNearEnd: ((Song) -> Void)?
    @ObservationIgnored var artworkProvider: ((Song) async -> UIImage?)?

    /// 实际在放的音质（读音频轨道得出）：“Hi-Res”“无损”“320k”“杜比”等
    private(set) var qualityTag: String?
    /// 播完这首就停（睡眠定时到点 / 用户选“播完当前歌曲”）
    var stopAfterCurrent = false {
        didSet { if stopAfterCurrent { dropPreloaded() } }
    }

    /// AVQueuePlayer：下一首提前排在后面，当前这首放完无缝接上
    @ObservationIgnored private let player = AVQueuePlayer()
    /// 预先解析好的下一首地址（地址有时效，10 分钟内有效）
    @ObservationIgnored private var prefetched: (key: String, stream: ResolvedStream, at: Date)?
    /// 已经排进 AVQueuePlayer 等着接上的下一首
    @ObservationIgnored private var preloaded: (key: String, item: AVPlayerItem, loader: CachingLoader?)?
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    /// 随机播放顺序：order[i] 是 queue 下标
    @ObservationIgnored private var order: [Int] = []
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var listenedMs: Int64 = 0
    @ObservationIgnored private var lastTick: CFTimeInterval = 0
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var wantPlay = false
    /// 正在取地址，播放器里还没有东西。这时也能暂停，取到后就不会自己响起来
    @ObservationIgnored private var loading = false
    /// 连着放不了的歌数：断网时不把整个队列都跳过去
    @ObservationIgnored private var failStreak = 0
    @ObservationIgnored private var fadeTask: Task<Void, Never>?
    @ObservationIgnored private let stateFile = AppDirs.support.appendingPathComponent("queue.json")
    @ObservationIgnored private var lastSave: CFTimeInterval = 0
    /// 当前歌的缓存下载器（AVAsset 只弱引用 delegate，这里要拿住）
    @ObservationIgnored private var cacheLoader: CachingLoader?
    /// 走缓存放失败的歌，重试一次时直接放在线地址
    @ObservationIgnored private var bypassCacheKey: String?

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        // 只有排了下一首时才自动往下走；否则放完停在原地，由 trackEnded 决定
        player.actionAtItemEnd = .pause
        // 隔空播放时始终由手机解码再传声音：把地址交给电视的话，它不认缓存用的自定义地址，也没有音效
        player.allowsExternalPlayback = false
        configureSession()
        updateOutput()
        observePlayer()
        setupRemoteCommands()
        restoreState()
    }

    // MARK: 音频会话

    @ObservationIgnored private var sessionObserved = false

    func configureSession() {
        let s = AVAudioSession.sharedInstance()
        let mix = Settings.shared.mixWithOthers
        if mix {
            try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        } else {
            // longFormAudio：隔空播放按“音乐”App 的方式走，选 HomePod 后系统提示音不跟着过去
            do { try s.setCategory(.playback, mode: .default, policy: .longFormAudio) } catch { try? s.setCategory(.playback, mode: .default) }
        }
        // 改设置时会再进来一次，监听只加一遍
        guard !sessionObserved else { return }
        sessionObserved = true
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: s, queue: .main) { [weak self] n in
            MainActor.assumeIsolated { self?.handleInterruption(n) }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: s, queue: .main) { [weak self] n in
            MainActor.assumeIsolated { self?.handleRouteChange(n) }
        }
    }

    private func handleInterruption(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .ended {
            let opts = (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            if opts.contains(.shouldResume) && wantPlay {
                try? AVAudioSession.sharedInstance().setActive(true)
                player.rate = speed
            }
        }
    }

    /// 拔出耳机 / 蓝牙断开时暂停，避免外放。
    private func handleRouteChange(_ n: Notification) {
        updateOutput()
        guard let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
        if reason == .oldDeviceUnavailable && Settings.shared.pauseOnNoisy { pause() }
    }

    private func updateOutput() {
        let out = AVAudioSession.sharedInstance().currentRoute.outputs.first
        let builtIn = out == nil || out?.portType == .builtInSpeaker || out?.portType == .builtInReceiver
        outputName = builtIn ? nil : out?.portName
    }

    private func observePlayer() {
        observers.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = status == .playing || (self.wantPlay && (self.loading || status == .waitingToPlayAtSpecifiedRate))
                self.isBuffering = self.loading || status == .waitingToPlayAtSpecifiedRate
                self.updateNowPlayingTime()
            }
        })
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        if player.timeControlStatus == .playing && lastTick > 0 {
            listenedMs += Int64(min(now - lastTick, 2) * 1000)
            failStreak = 0
        }
        lastTick = now
        if durationMs <= 0, let d = player.currentItem?.duration, d.isNumeric {
            durationMs = Int64(d.seconds * 1000)
            updateNowPlaying()
        }
        if now - lastSave > 5 { saveProgress() }
        prepareNextIfNeeded()
    }

    // MARK: 预载下一首

    /// 放了 5 秒后先把下一首的地址取好（手动切歌时省掉取地址的等待）；
    /// 离结尾 30 秒时建好播放项排到后面，放完无缝接上。
    private func prepareNextIfNeeded() {
        guard current != nil, player.currentItem != nil, !stopAfterCurrent,
              let n = nextIndex(manual: false), n != index, queue.indices.contains(n) else { return }
        let next = queue[n]
        let pos = positionMs
        if pos > 5000, prefetched?.key != next.key, prefetchTask == nil {
            prefetchTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.prefetchTask = nil }
                guard let s = await self.resolver?(next), !Task.isCancelled else { return }
                self.prefetched = (next.key, s, Date())
            }
        }
        if durationMs > 0, pos > durationMs - 30_000, preloaded?.key != next.key,
           let p = prefetched, p.key == next.key, Date().timeIntervalSince(p.at) < 600 {
            dropPreloaded()
            let (item, loader) = makeItem(p.stream)
            guard player.canInsert(item, after: player.currentItem) else { loader?.cancel(); return }
            player.insert(item, after: player.currentItem)
            player.actionAtItemEnd = .advance
            preloaded = (next.key, item, loader)
        }
    }

    /// 队列或播放顺序变了：已排好的下一首和预取的地址都不一定对了
    private func invalidateNext() {
        dropPreloaded()
        prefetched = nil
        prefetchTask?.cancel()
        prefetchTask = nil
    }

    /// 排在后面的那首作废（队列变了、换了播放顺序等）
    private func dropPreloaded() {
        guard let p = preloaded else { return }
        player.remove(p.item)
        p.loader?.cancel()
        preloaded = nil
        player.actionAtItemEnd = .pause
    }

    private func makeItem(_ stream: ResolvedStream) -> (AVPlayerItem, CachingLoader?) {
        let asset: AVURLAsset
        var loader: CachingLoader?
        if let key = stream.cacheKey, AudioCache.enabled, key != bypassCacheKey {
            let l = CachingLoader(remote: stream.url, headers: stream.headers, key: key)
            asset = AVURLAsset(url: l.assetURL)
            asset.resourceLoader.setDelegate(l, queue: l.queue)
            l.start()
            loader = l
        } else {
            var options: [String: Any] = [:]
            if !stream.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = stream.headers }
            // 变码率的 MP3 拖动进度时位置是估算的，歌词会跟着偏；本地文件让系统算准
            if stream.url.isFileURL { options[AVURLAssetPreferPreciseDurationAndTimingKey] = true }
            asset = AVURLAsset(url: stream.url, options: options)
        }
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        AudioTap.attach(to: item)
        return (item, loader)
    }

    /// 读音频轨道的格式，得出实际音质标签。
    private func detectQuality(_ item: AVPlayerItem) {
        qualityTag = nil
        Task { @MainActor [weak self] in
            guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first,
                  let desc = (try? await track.load(.formatDescriptions))?.first,
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else { return }
            let rate = (try? await track.load(.estimatedDataRate)) ?? 0
            guard let self, self.player.currentItem === item else { return }
            self.qualityTag = Self.qualityLabel(asbd, bitrate: rate)
        }
    }

    nonisolated static func qualityLabel(_ a: AudioStreamBasicDescription, bitrate: Float) -> String? {
        let id = a.mFormatID
        if id == kAudioFormatEnhancedAC3 || id == kAudioFormatAC3 { return "杜比" }
        if id == kAudioFormatFLAC || id == kAudioFormatAppleLossless || id == kAudioFormatLinearPCM {
            // 无损格式的位深放在 formatFlags 里：1=16 bit, 2=20, 3=24, 4=32
            let bits = a.mBitsPerChannel > 0 ? Int(a.mBitsPerChannel) : [0, 16, 20, 24, 32][min(4, Int(a.mFormatFlags & 0x7))]
            return (bits >= 24 || a.mSampleRate > 48_000) ? "Hi-Res" : "无损"
        }
        guard bitrate > 0 else { return nil }
        let k = Int((bitrate / 1000).rounded())
        // 常见档位就近取整，显示得干净些
        let snapped = [96, 128, 192, 256, 320].min { abs($0 - k) < abs($1 - k) } ?? k
        return "\(abs(snapped - k) <= 24 ? snapped : k)k"
    }

    // MARK: 进度

    /// 当前播放位置（毫秒）。直接问播放器，逐字歌词每帧调用。
    var positionMs: Int64 {
        // 跳转完成前播放器报的还是旧位置，先按目标算，进度条和歌词不会往回闪
        if let s = seekingTo { return s.ms }
        let t = player.currentTime()
        return t.isNumeric ? Int64(t.seconds * 1000) : 0
    }

    func seek(to ms: Int64) {
        // 重启后还没点播放：先记下位置，点播放时从这里开始
        if player.currentItem == nil { pendingResume = max(0, ms); saveState(); return }
        let id = UUID()
        seekingTo = (id, max(0, ms))
        player.seek(to: CMTime(value: max(0, ms), timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.seekingTo?.id == id { self.seekingTo = nil }
                self.updateNowPlayingTime()
            }
        }
    }
    @ObservationIgnored private var seekingTo: (id: UUID, ms: Int64)?

    // MARK: 队列操作

    func play(_ songs: [Song], startAt: Int = 0, fm: Bool = false) {
        // 无版权的歌也放进队列：打开自动换源时会去别的平台找，找不到再跳过
        // 队列里按歌曲认位置，同一首只留一份
        var seen = Set<String>()
        let list = songs.filter { (Settings.shared.autoSwitchSource || !$0.unavailable) && seen.insert($0.key).inserted }
        guard !list.isEmpty else { errorMessage = "没有可播放的歌曲"; return }
        failStreak = 0
        let target = songs.indices.contains(startAt) ? songs[startAt] : list[0]
        queue = list
        let i = list.firstIndex(where: { $0.key == target.key }) ?? 0
        fmActive = fm
        rebuildOrder(keeping: i)
        load(index: i, autoplay: true)
    }

    func shuffleAll(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        shuffle = true
        play(songs, startAt: Int.random(in: 0..<songs.count))
    }

    func playNext(_ song: Song) {
        invalidateNext()
        if queue.isEmpty { play([song]); return }
        if let existing = queue.firstIndex(where: { $0.key == song.key }), existing != index {
            removeAt(existing)
        }
        guard queue.firstIndex(where: { $0.key == song.key }) == nil else { return }
        queue.insert(song, at: index + 1)
        rebuildOrder(keeping: index, insertedNextTo: index + 1)
        saveState()
    }

    func addToQueue(_ songs: [Song]) {
        if queue.isEmpty { play(songs); return }
        var have = Set(queue.map(\.key))
        let fresh = songs.filter { (!$0.unavailable || Settings.shared.autoSwitchSource) && have.insert($0.key).inserted }
        queue.append(contentsOf: fresh)
        order.append(contentsOf: (queue.count - fresh.count)..<queue.count)
        saveState()
        if waitingForMore, !fresh.isEmpty, let n = nextIndex(manual: true) { load(index: n, autoplay: true) }
    }

    /// 在当前歌后面追加（自动续播、私人 FM 用），不打断播放。
    func append(_ songs: [Song]) { addToQueue(songs) }

    func removeAt(_ i: Int) {
        guard queue.indices.contains(i), i != index else { return }
        invalidateNext()
        queue.remove(at: i)
        if i < index { index -= 1 }
        order = order.filter { $0 != i }.map { $0 > i ? $0 - 1 : $0 }
        saveState()
    }

    func move(from: Int, to: Int) {
        guard queue.indices.contains(from), queue.indices.contains(to), from != to else { return }
        invalidateNext()
        let cur = current
        let s = queue.remove(at: from)
        queue.insert(s, at: to)
        if let cur, let ni = queue.firstIndex(where: { $0.key == cur.key }) { index = ni }
        rebuildOrder(keeping: index)
        saveState()
    }

    func clearQueue() {
        guard let cur = current else { return }
        invalidateNext()
        queue = [cur]
        index = 0
        order = [0]
        saveState()
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        failStreak = 0
        load(index: i, autoplay: true)
    }

    // MARK: 播放控制

    func togglePlay() { isPlaying ? pause() : resume() }

    func resume() {
        guard current != nil else { return }
        wantPlay = true
        // 地址还在取：取到就会放
        if loading { isPlaying = true; return }
        failStreak = 0
        // 上次没放起来（断网、地址过期）：重新取地址，从停下的地方接着放
        if player.currentItem?.status == .failed {
            load(index: index, autoplay: true, resumeAt: positionMs)
            return
        }
        if player.currentItem == nil {
            // 重启后恢复的队列：从上次的位置接着放
            let at = pendingResume
            pendingResume = 0
            load(index: index, autoplay: true, resumeAt: at)
            return
        }
        try? AVAudioSession.sharedInstance().setActive(true)
        if Settings.shared.fadePlayPause {
            player.volume = 0
            player.rate = speed
            fade(to: 1)
        } else {
            player.volume = 1
            player.rate = speed
        }
        updateNowPlayingTime()
    }

    func pause() {
        wantPlay = false
        waitingForMore = false
        if loading { isPlaying = false; return }
        if Settings.shared.fadePlayPause && isPlaying {
            fade(to: 0) { [weak self] in self?.player.pause() }
        } else {
            player.pause()
        }
        saveState()
    }

    private func fade(to target: Float, then done: (() -> Void)? = nil) {
        fadeTask?.cancel()
        let start = player.volume
        fadeTask = Task { @MainActor [weak self] in
            let steps = 10
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: 18_000_000)
                if Task.isCancelled { return }
                self?.player.volume = start + (target - start) * Float(i) / Float(steps)
            }
            done?()
            if target == 0 { self?.player.volume = 1 }
        }
    }

    func next() {
        guard let n = nextIndex(manual: true) else {
            if fmActive, let cur = current { waitingForMore = true; onNearEnd?(cur) }
            return
        }
        load(index: n, autoplay: true)
    }

    /// 播放超过 3 秒时“上一首”回到本曲开头（同 iOS 音乐）。
    func previous() {
        if positionMs > 3000 || queue.count <= 1 { seek(to: 0); return }
        let pos = order.firstIndex(of: index) ?? 0
        let p = pos > 0 ? order[pos - 1] : (repeatMode == .all ? order.last ?? index : index)
        load(index: p, autoplay: true)
    }

    func toggleShuffle() {
        invalidateNext()
        shuffle.toggle()
        rebuildOrder(keeping: index)
        saveState()
    }

    func cycleRepeat() {
        invalidateNext()
        repeatMode = switch repeatMode { case .off: .all; case .all: .one; case .one: .off }
        saveState()
    }

    func setSpeed(_ s: Float) {
        speed = s
        player.currentItem?.audioTimePitchAlgorithm = .timeDomain
        if isPlaying { player.rate = s }
        updateNowPlayingTime()
    }

    private func nextIndex(manual: Bool) -> Int? {
        guard !queue.isEmpty, let pos = order.firstIndex(of: index) else { return nil }
        if !manual && repeatMode == .one { return index }
        if pos + 1 < order.count { return order[pos + 1] }
        return repeatMode == .all || (manual && repeatMode == .one) ? order.first : nil
    }

    private func rebuildOrder(keeping cur: Int, insertedNextTo: Int? = nil) {
        let all = Array(queue.indices)
        if shuffle {
            var rest = all.filter { $0 != cur }.shuffled()
            if let ins = insertedNextTo, let k = rest.firstIndex(of: ins) {
                rest.remove(at: k)
                rest.insert(ins, at: 0)
            }
            order = queue.indices.contains(cur) ? [cur] + rest : rest
        } else {
            order = all
        }
    }

    // MARK: 加载

    private func load(index i: Int, autoplay: Bool, resumeAt: Int64 = 0) {
        guard queue.indices.contains(i) else { return }
        let previous = current
        let listened = listenedMs
        listenedMs = 0
        lastTick = 0
        index = i
        durationMs = queue[i].durationMs
        let song = queue[i]
        onSongChange?(previous, song, listened)
        waitingForMore = false
        // 刚点了暂停还在淡出时切歌：淡出结束会再暂停一次，得先取消，否则新歌放不出来
        fadeTask?.cancel()
        player.volume = 1
        pendingResume = 0
        seekingTo = nil
        // 快到队尾就让外部补歌。放在这里，手动切歌、点队列里的歌、自然放完都会走到
        if (order.count - 1 - (order.firstIndex(of: i) ?? 0)) < (fmActive ? 2 : 1) { onNearEnd?(song) }
        wantPlay = autoplay
        artwork = nil
        qualityTag = nil
        updateNowPlaying()
        loadArtwork(song)
        loadTask?.cancel()

        // 下一首已经排好：直接接上（自然放完时 AVQueuePlayer 已经切过去了，手动切歌就往前推一格）
        if resumeAt == 0, let p = preloaded, p.key == song.key, p.item.status != .failed, player.items().contains(p.item) {
            preloaded = nil
            loading = false
            if player.currentItem !== p.item { player.advanceToNextItem() }
            player.actionAtItemEnd = .pause
            cacheLoader?.cancel()
            cacheLoader = p.loader
            prefetched = nil
            observeItem(p.item)
            detectQuality(p.item)
            let d = p.item.duration
            if d.isNumeric { durationMs = Int64(d.seconds * 1000) }
            if autoplay {
                try? AVAudioSession.sharedInstance().setActive(true)
                player.volume = 1
                player.rate = speed
            } else {
                player.pause()
            }
            isBuffering = p.item.status != .readyToPlay
            saveState()
            return
        }
        dropPreloaded()

        loading = true
        player.pause()
        player.replaceCurrentItem(with: nil)
        isBuffering = true
        isPlaying = autoplay
        updateNowPlayingTime()
        let early = prefetched.flatMap { $0.key == song.key && Date().timeIntervalSince($0.at) < 600 ? $0.stream : nil }
        prefetched = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let resolved: ResolvedStream?
            if let early { resolved = early } else { resolved = await self.resolver?(song) }
            guard let stream = resolved else {
                if Task.isCancelled { return }
                self.loading = false
                self.isBuffering = false
                self.isPlaying = false
                self.pendingResume = resumeAt
                self.failStreak += 1
                // 放不了就跳下一首；连着几首都不行多半是断网，停下来，不把队列跳光
                guard self.failStreak < 5 else {
                    self.wantPlay = false
                    self.errorMessage = "连续几首都放不了，请检查网络"
                    return
                }
                self.errorMessage = "无法播放《\(song.title)》"
                if self.wantPlay, let n = self.nextIndex(manual: false), n != i { self.load(index: n, autoplay: true) }
                return
            }
            if Task.isCancelled { return }
            self.loading = false
            self.cacheLoader?.cancel()
            let (item, loader) = self.makeItem(stream)
            self.cacheLoader = loader
            self.observeItem(item)
            self.detectQuality(item)
            self.player.replaceCurrentItem(with: item)
            if resumeAt > 0 { self.seek(to: resumeAt) }
            // 取地址的时候可能点了暂停（或又点了播放），以最后一次为准
            if self.wantPlay {
                try? AVAudioSession.sharedInstance().setActive(true)
                self.player.volume = 1
                self.player.rate = self.speed
            } else {
                self.isBuffering = false
            }
            self.saveState()
        }
    }

    private func observeItem(_ item: AVPlayerItem) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackEnded() }
        }
        itemObserver = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            let status = it.status
            let err = it.error?.localizedDescription
            let dur = it.duration
            Task { @MainActor in
                guard let self, self.player.currentItem === it else { return }
                if status == .failed {
                    // 走缓存没放起来（格式不认等）：这首改成直接放在线地址再试一次
                    if let key = self.cacheLoader?.key, self.bypassCacheKey != key {
                        self.bypassCacheKey = key
                        self.cacheLoader?.cancel()
                        self.cacheLoader = nil
                        // 失败时 isPlaying 已经是 false，要按用户本来想不想放来决定
                        self.load(index: self.index, autoplay: self.wantPlay, resumeAt: self.positionMs)
                        return
                    }
                    // 缓存里的文件坏了：删掉，重新从网上取
                    if let u = (it.asset as? AVURLAsset)?.url, u.isFileURL, u.deletingLastPathComponent().lastPathComponent == AudioCache.dir.lastPathComponent {
                        try? FileManager.default.removeItem(at: u)
                        self.load(index: self.index, autoplay: self.wantPlay, resumeAt: self.positionMs)
                        return
                    }
                    self.player.pause()
                    self.isBuffering = false
                    self.isPlaying = false
                    self.errorMessage = "播放失败：\(err ?? "未知错误")"
                } else if status == .readyToPlay, dur.isNumeric {
                    self.durationMs = Int64(dur.seconds * 1000)
                    self.updateNowPlaying()
                }
            }
        }
    }
    /// 只盯当前这首，换歌时旧的自动作废
    @ObservationIgnored private var itemObserver: NSKeyValueObservation?

    private func trackEnded() {
        if stopAfterCurrent {
            // 停在下一首的开头，下次点播放直接从下一首开始
            stopAfterCurrent = false
            if let n = nextIndex(manual: false), n != index { load(index: n, autoplay: false) } else { pause(); seek(to: 0) }
            return
        }
        if repeatMode == .one { seek(to: 0); player.rate = speed; return }
        if let n = nextIndex(manual: false) {
            load(index: n, autoplay: true)
        } else {
            wantPlay = false
            player.pause()
            seek(to: 0)
            // 放到头了还没补上（比如刚才断网）：再要一次，歌到了接着放
            if let cur = current { waitingForMore = true; onNearEnd?(cur) }
        }
    }

    /// 地址过期等情况：重新解析当前歌并接着播。
    func reloadCurrent() {
        guard index >= 0 else { return }
        load(index: index, autoplay: isPlaying, resumeAt: positionMs)
    }

    // MARK: 锁屏 / 控制中心

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.resume() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.togglePlay() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.previous() }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: Int64(e.positionTime * 1000)) }
            return .success
        }
    }

    func updateNowPlaying() {
        guard let s = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: lyricLine ?? s.title,
            MPMediaItemPropertyArtist: lyricLine != nil ? "\(s.title) - \(s.artistText)" : s.artist,
            MPMediaItemPropertyAlbumTitle: s.album,
            MPMediaItemPropertyPlaybackDuration: Double(durationMs) / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(positionMs) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying && !isBuffering ? Double(speed) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func updateNowPlayingTime() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { updateNowPlaying(); return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(positionMs) / 1000
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying && !isBuffering ? Double(speed) : 0
        info[MPMediaItemPropertyPlaybackDuration] = Double(durationMs) / 1000
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork(_ song: Song) {
        Task { @MainActor [weak self] in
            guard let self, let img = await self.artworkProvider?(song), self.current?.key == song.key else { return }
            self.artwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            self.updateNowPlaying()
        }
    }

    // MARK: 保存 / 恢复

    private struct SavedState: Codable {
        var queue: [Song]
        var index: Int
        var positionMs: Int64
        var shuffle: Bool
        var repeatMode: RepeatMode
        var fm: Bool?
    }

    /// 只记进度。播放中每 5 秒一次，不把整个队列重写一遍。
    func saveProgress() {
        lastSave = CACurrentMediaTime()
        guard let s = current else { return }
        let pos = player.currentItem == nil ? pendingResume : positionMs
        UserDefaults.standard.set(["key": s.key, "ms": NSNumber(value: pos)], forKey: "queue_progress")
    }

    /// 排队写，先存的不会盖掉后存的
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "klang.queue.save", qos: .utility)

    func saveState() {
        saveProgress()
        let pos = player.currentItem == nil ? pendingResume : positionMs
        let st = SavedState(queue: queue, index: index, positionMs: pos, shuffle: shuffle, repeatMode: repeatMode, fm: fmActive)
        let url = stateFile
        saveQueue.async {
            if let d = try? JSONEncoder().encode(st) { try? d.write(to: url, options: .atomic) }
        }
    }

    /// 重启后恢复上次的队列和进度（暂停状态，点播放才去取地址）。
    private func restoreState() {
        guard let d = try? Data(contentsOf: stateFile), let st = try? JSONDecoder().decode(SavedState.self, from: d),
              st.queue.indices.contains(st.index) else { return }
        // 旧版本存的队列里可能有重复的歌
        var seen = Set<String>()
        queue = st.queue.filter { seen.insert($0.key).inserted }
        index = queue.firstIndex { $0.key == st.queue[st.index].key } ?? 0
        shuffle = st.shuffle
        repeatMode = st.repeatMode
        fmActive = st.fm ?? false
        durationMs = queue[index].durationMs
        rebuildOrder(keeping: index)
        pendingResume = st.positionMs
        if let p = UserDefaults.standard.dictionary(forKey: "queue_progress"), p["key"] as? String == queue[index].key,
           let ms = (p["ms"] as? NSNumber)?.int64Value { pendingResume = ms }
        updateNowPlaying()
    }

    @ObservationIgnored private var pendingResume: Int64 = 0

    /// 锁屏 / 控制中心标题显示的歌词（设置里打开时由 AppModel 更新）
    @ObservationIgnored var lyricLine: String? {
        didSet { if lyricLine != oldValue { updateNowPlaying() } }
    }

    /// 当前播放项（信号路径显示用）
    var currentAsset: AVAsset? { player.currentItem?.asset }

    /// 上次保存的进度（还没真正加载时界面显示用）。
    var restoredPositionMs: Int64 { pendingResume }
}
