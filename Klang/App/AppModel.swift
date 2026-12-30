import Foundation
import Observation
import SwiftUI
import UIKit

/// 首页各块的数据。
struct HomeState {
    var neteaseDaily: Load<[Song]> = .idle
    var recommendPlaylists: Load<[CloudPlaylist]> = .idle
    var toplists: Load<[CloudPlaylist]> = .idle
    var newSongs: Load<[Song]> = .idle
    var hotPlaylists: Load<[CloudPlaylist]> = .idle
    var neteasePlaylists: Load<[CloudPlaylist]> = .idle
    var qqRadar: Load<[Song]> = .idle
    var qqPlaylists: Load<[CloudPlaylist]> = .idle
    var biliHot: Load<[Song]> = .idle
    var biliPlaylists: Load<[CloudPlaylist]> = .idle
}

enum AppTab: Hashable { case home, library, me, search }

enum LyricsState: Equatable {
    case none
    case loading
    case ready([LyricLine])
    case empty
}

/// 应用的总状态，对应安卓版 MainViewModel + CloudViewModel。
@MainActor
@Observable
final class AppModel {
    /// 界面、Siri / 快捷指令和桌面快捷菜单共用同一份
    static let shared = AppModel()

    @ObservationIgnored private var accountsLoaded = false
    /// 正在补歌，避免同时补两次
    @ObservationIgnored private var fillingQueue = false

    let settings = Settings.shared
    let player = Player()
    let playlists = PlaylistStore()
    let downloads = DownloadStore()
    let dsp = DspController()
    @ObservationIgnored let netease: NeteaseApi
    @ObservationIgnored let qq: QQMusicApi
    @ObservationIgnored let bili = BiliApi()
    @ObservationIgnored let lyricsRepo: LyricsRepository
    @ObservationIgnored let history = HistoryStore()
    @ObservationIgnored let listCache = ListCache()
    @ObservationIgnored let library = LocalLibrary()

    var home = HomeState()
    /// 当前标签和各标签的导航栈
    var tab: AppTab = .home
    var paths: [AppTab: [Route]] = [:]
    var nowPlayingOpen = false
    let transition = PlayerTransition()
    /// 要加入歌单的歌（非空时弹出选择歌单）
    var addToPlaylistSongs: [Song]?

    func push(_ r: Route) {
        nowPlayingOpen = false
        paths[tab, default: []].append(r)
    }

    var neteaseAccount: NeteaseAccount?
    var qqAccount: QQAccount?
    var biliAccount: BiliAccount?
    var neteaseLiked: Set<String> = []
    var recent: [Song] = []
    var lyrics: LyricsState = .none
    /// 用户自己校准的时间差
    var lyricOffset: Int64 = 0
    /// 放的是试听片段时，片段在整首歌里的起点
    var lyricShift: Int64 = 0
    var toast: String?
    /// 换源播放的歌：歌曲 key -> 实际来源平台（播放页显示）
    var altSource: [String: SongSource] = [:]
    /// 换源后实际放的那首；试听片段在整首歌里的起点
    @ObservationIgnored private var altSong: [String: Song] = [:]
    @ObservationIgnored private var trialShift: [String: Int64] = [:]

    /// 本地音乐
    var localSongs: [Song] = []
    var scanning = false

    /// 打开的歌单 / 歌手 / 专辑页的数据（按 来源:ID 存）
    var playlistPages: [String: Load<[Song]>] = [:]
    var artistPages: [String: Load<ArtistPage>] = [:]
    var albumPages: [String: Load<AlbumPage>] = [:]

    init() {
        let n = NeteaseApi()
        let q = QQMusicApi()
        netease = n
        qq = q
        lyricsRepo = LyricsRepository(netease: n, qq: q)
        player.resolver = { [weak self] song in await self?.resolve(song) }
        player.artworkProvider = { song in await ImageLoader.shared.image(song.coverUrl, size: 600) }
        player.onSongChange = { [weak self] prev, song, listened in
            self?.songChanged(prev: prev, song: song, listenedMs: listened)
        }
        player.onNearEnd = { [weak self] song in self?.continuePlaying(after: song) }
        downloads.resolver = { [weak self] song in
            guard let self else { throw HTTPError.message("下载不可用") }
            return try await self.downloadSource(song)
        }
        downloads.onFinished = { [weak self] song in
            guard let self else { return }
            Task { _ = await self.lyricsRepo.load(song, allowOnline: true) }
        }
        let launched = Date()
        Task.detached(priority: .utility) { AudioCache.cleanUp(before: launched) }
        Task { await bootstrap() }
        startLyricTitleLoop()
    }

    private func bootstrap() async {
        neteaseAccount = await netease.account
        qqAccount = await qq.account
        biliAccount = await bili.account
        accountsLoaded = true
        Task { await listCache.pruneDaily(today: Self.today()) }
        recent = await history.recentSongs()
        localSongs = await library.cached()
        if let s = player.current { loadLyrics(s) }
        refreshHome()
        rescanLibrary()
        await netease.verifyLogin()
        await syncNeteaseAccount()
        await qq.verifyLogin()
        await syncQQAccount()
        await bili.verifyLogin()
        await syncBiliAccount()
    }

    func syncNeteaseAccount() async {
        let acc = await netease.account
        let changed = acc != neteaseAccount
        neteaseAccount = acc
        // 没取到（断网）时保留原来的，不把红心都清掉
        if acc == nil { neteaseLiked = [] } else if let liked = await netease.liked { neteaseLiked = liked }
        if changed { refreshNeteaseHome() }
    }

    func syncQQAccount() async {
        let acc = await qq.account
        let changed = acc != qqAccount
        qqAccount = acc
        if changed { refreshQQHome() }
    }

    func syncBiliAccount() async {
        let acc = await bili.account
        let changed = acc != biliAccount
        biliAccount = acc
        if changed { refreshBiliHome() }
    }

    func account(_ s: SongSource) -> (name: String, avatar: String?)? {
        switch s {
        case .netease: return neteaseAccount.map { ($0.nickname, $0.avatarUrl) }
        case .qq: return qqAccount.map { ($0.nickname, nil) }
        case .bili: return biliAccount.map { ($0.nickname, $0.avatarUrl) }
        case .local: return nil
        }
    }

    func showToast(_ s: String) {
        toast = s
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toast == s { toast = nil }
        }
    }

    // MARK: 播放

    private func resolve(_ song: Song) async -> ResolvedStream? {
        // 下载过的歌优先用本地文件
        if let f = downloads.fileFor(song.key) {
            altSource[song.key] = nil
            setAudioVersion(song, alt: nil, shiftMs: 0)
            return ResolvedStream(url: f)
        }
        switch song.source {
        case .local:
            guard let p = song.localPath else { return nil }
            let url = AppDirs.documents.appendingPathComponent(p)
            return FileManager.default.fileExists(atPath: url.path) ? ResolvedStream(url: url) : nil
        default:
            if let s = await streamFor(song) {
                altSource[song.key] = nil
                if !s.trial { setAudioVersion(song, alt: nil, shiftMs: 0); return s.stream }
                // 只给了试听片段：先找别的平台的完整版，找不到再放试听
                if let full = await alternative(for: song) { return full }
                setAudioVersion(song, alt: nil, shiftMs: s.trialStartMs)
                return s.stream
            }
            return await alternative(for: song)
        }
    }

    /// 这首歌在自己平台上的地址。trial = 只是会员歌的试听片段。
    private func streamFor(_ song: Song) async -> (stream: ResolvedStream, trial: Bool, trialStartMs: Int64)? {
        let quality = settings.quality(for: song.source)
        let cacheKey = "\(song.key)|\(quality)"
        // 以前完整听过、还在缓存里的，直接放本地文件，不用联网
        if AudioCache.enabled, let f = AudioCache.file(for: cacheKey) { return (ResolvedStream(url: f), false, 0) }
        if song.source == .netease {
            guard let info = await netease.streamInfo(song.id, quality: quality), let url = URL(string: info.url) else { return nil }
            let headers = ["Referer": "https://music.163.com/", "User-Agent": NeteaseClient.userAgent]
            // 试听片段不进缓存，免得以后一直放到半截
            return (ResolvedStream(url: url, headers: headers, cacheKey: info.trial ? nil : cacheKey), info.trial, info.trialStartMs)
        }
        guard let (url, headers, _) = try? await remoteSource(song, quality: quality) else { return nil }
        return (ResolvedStream(url: url, headers: headers, cacheKey: cacheKey), false, 0)
    }

    /// 记下实际放的是哪个版本，歌词跟着它走。取地址比读歌词晚，正在放的这首变了要重读。
    private func setAudioVersion(_ song: Song, alt: Song?, shiftMs: Int64) {
        guard altSong[song.key]?.key != alt?.key || trialShift[song.key] ?? 0 != shiftMs else { return }
        altSong[song.key] = alt
        trialShift[song.key] = shiftMs == 0 ? nil : shiftMs
        if player.current?.key == song.key { loadLyrics(song) }
    }

    /// 换源：按歌名和歌手去其他平台搜同一首，能放就用它。
    private func alternative(for song: Song) async -> ResolvedStream? {
        guard settings.autoSwitchSource else { return nil }
        let firstArtist = song.artist.split(whereSeparator: { "/、,&".contains($0) }).first.map(String.init) ?? ""
        let kw = "\(song.title) \(firstArtist)".trimmingCharacters(in: .whitespaces)
        for src in [SongSource.netease, .qq, .bili] where src != song.source {
            let found: [Song]
            switch src {
            case .netease: found = (try? await netease.search(kw, limit: 10)) ?? []
            case .qq: found = (try? await qq.search(kw, limit: 10)) ?? []
            case .bili: found = (try? await bili.search(kw)) ?? []
            case .local: found = []
            }
            for cand in SourceMatch.candidates(for: song, in: found, loose: src == .bili).prefix(2) {
                if let s = await streamFor(cand), !s.trial {
                    altSource[song.key] = src
                    setAudioVersion(song, alt: cand, shiftMs: 0)
                    // 提前取下一首的地址时也会走到这里，那时不提示
                    if player.current?.key == song.key { showToast("已改用\(src.label)音源") }
                    return s.stream
                }
            }
        }
        return nil
    }

    /// 云端歌曲的真实地址和需要的请求头；返回实际音质。
    private func remoteSource(_ song: Song, quality: String) async throws -> (URL, [String: String], String) {
        switch song.source {
        case .netease:
            guard let info = await netease.streamInfo(song.id, quality: quality), let url = URL(string: info.url) else {
                throw HTTPError.message("取不到播放地址，可能需要登录或会员")
            }
            // 只有下载会走到这里：试听片段不当整首存下来
            if info.trial { throw HTTPError.message("这首歌需要会员，只能试听") }
            return (url, ["Referer": "https://music.163.com/", "User-Agent": NeteaseClient.userAgent], info.level)
        case .qq:
            guard let s = await qq.streamUrl(song.id, quality: quality, knownMediaMid: song.mediaMid), let url = URL(string: s) else {
                throw HTTPError.message("取不到播放地址，可能需要登录或会员")
            }
            return (url, ["Referer": "https://y.qq.com/", "User-Agent": QQMusicClient.webUA], quality)
        case .bili:
            let s = try await bili.streamUrl(song.id, quality: quality)
            guard let url = URL(string: s) else { throw HTTPError.message("播放地址无效") }
            return (url, ["Referer": "https://www.bilibili.com/", "User-Agent": BiliApi.userAgent], quality)
        case .local:
            throw HTTPError.message("本地歌曲不需要下载")
        }
    }

    private func downloadSource(_ song: Song) async throws -> (URL, [String: String], String) {
        let q = settings.downloadQualityLossless ? "lossless" : settings.quality(for: song.source)
        return try await remoteSource(song, quality: q)
    }

    func play(_ songs: [Song], _ index: Int) { player.play(songs, startAt: index) }

    private func songChanged(prev: Song?, song: Song?, listenedMs: Int64) {
        if let prev, listenedMs > 5000 {
            let done = prev.durationMs > 0 && Double(listenedMs) >= Double(prev.durationMs) * 0.8
            Task {
                await history.append(PlayRecord(song: prev, atMs: Int64(Date().timeIntervalSince1970 * 1000), listenedMs: listenedMs, completed: done))
                var list = await history.recentSongs()
                // 正在放的这首还没写进记录，补在最前面
                if let cur = player.current { list.removeAll { $0.key == cur.key }; list.insert(cur, at: 0) }
                recent = list
            }
        }
        player.lyricLine = nil
        if let song {
            if recent.first?.key != song.key {
                recent.removeAll { $0.key == song.key }
                recent.insert(song, at: 0)
            }
            loadLyrics(song)
            // 提前把播放页要用的大封面和取色准备好，点开播放页时不用现算
            if settings.coverTheme { Task { _ = await PaletteCache.load(song.coverUrl) } }
            // 顺便把队列里下一首的大封面也载好，切过去时直接有图
            let q = player.queue
            if let i = q.firstIndex(where: { $0.key == song.key }), i + 1 < q.count {
                let next = q[i + 1]
                Task {
                    if settings.coverTheme { _ = await PaletteCache.load(next.coverUrl) }
                    else { _ = await ImageLoader.shared.image(next.coverUrl, size: 600) }
                }
            }
        } else {
            lyrics = .none
        }
    }

    /// 队列快播完：私人 FM 补歌，或按设置自动续播相似歌曲。
    private func continuePlaying(after song: Song) {
        guard !fillingQueue else { return }
        fillingQueue = true
        Task {
            defer { fillingQueue = false }
            if player.fmActive {
                // 每次只给三首，偶尔全是放过的：多要几次，直到有新歌
                for _ in 0..<4 {
                    let more = await netease.personalFm()
                    guard player.fmActive else { return }
                    let have = Set(player.queue.map(\.key))
                    let fresh = more.filter { !have.contains($0.key) }
                    if !fresh.isEmpty { player.append(fresh); return }
                    try? await Task.sleep(nanoseconds: 800_000_000)
                }
                return
            }
            guard settings.autoContinue, !song.isLocal, player.repeatMode == .off else { return }
            var more: [Song] = []
            switch song.source {
            case .netease:
                more = await netease.similarSongs(song.id)
                if more.isEmpty, let a = song.artistId { more = await netease.artistTopSongs(a) }
            case .qq:
                if let a = song.artistId { more = await qq.artistTopSongs(a) }
            case .bili:
                more = await bili.related(song.id)
            case .local: break
            }
            // 等的时候换了别的队列，就不往里加了
            guard !player.fmActive, player.queue.contains(where: { $0.key == song.key }) else { return }
            let have = Set(player.queue.map(\.key))
            player.append(Array(more.filter { !$0.unavailable && !have.contains($0.key) }.shuffled().prefix(15)))
        }
    }

    func startPersonalFm() {
        Task { if !(await playFm()) { showToast("私人 FM 暂时没有内容") } }
    }

    func playFm() async -> Bool {
        let songs = await netease.personalFm()
        guard !songs.isEmpty else { return false }
        player.play(songs, fm: true)
        return true
    }

    /// “我喜欢”对应的云端歌单，优先网易云。
    var likedPlaylist: CloudPlaylist? {
        cloudPlaylists.first { $0.isLiked && $0.source == .netease } ?? cloudPlaylists.first { $0.isLiked }
    }

    /// 播放“我喜欢”：有云端的放云端，否则放本地收藏。刚启动时会等登录状态和歌单读出来。
    func playLiked() async -> Bool {
        for _ in 0..<50 where !accountsLoaded { try? await Task.sleep(nanoseconds: 100_000_000) }
        if neteaseAccount != nil || qqAccount != nil {
            for _ in 0..<80 where likedPlaylist == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        var songs: [Song] = []
        if let p = likedPlaylist {
            let key = playlistKey(p)
            // 先用本机存的列表，马上能放；同时在后台更新
            songs = playlistPages[key]?.value ?? []
            if songs.isEmpty, let cached: [Song] = await listCache.get(key) { songs = cached }
            if songs.isEmpty { songs = (try? await tracks(of: p)) ?? [] }
            openPlaylist(p, force: true)
        }
        if songs.isEmpty { songs = playlists.favorites?.songs ?? [] }
        guard !songs.isEmpty else { return false }
        if player.shuffle { player.shuffleAll(songs) } else { player.play(songs) }
        return true
    }

    /// 接着放上次的歌。没有可放的返回 false。
    func resumeLast() -> Bool {
        guard player.current != nil else { return false }
        if !player.isPlaying { player.resume() }
        return true
    }

    /// 长按桌面图标的快捷菜单（type 写在 project.yml 的 UIApplicationShortcutItems 里）。
    func performQuickAction(_ type: String) {
        switch type {
        case "resume":
            if resumeLast() { nowPlayingOpen = true } else { showToast("还没有播放过歌曲") }
        case "liked":
            Task { if !(await playLiked()) { showToast("还没有喜欢的歌曲") } }
        case "fm":
            Task { if !(await playFm()) { showToast(neteaseAccount == nil ? "登录网易云音乐后可用" : "私人 FM 暂时没有内容") } }
        case "search":
            nowPlayingOpen = false
            tab = .search
        default: break
        }
    }

    func fmTrashCurrent() {
        guard let s = player.current else { return }
        Task {
            _ = await netease.fmTrash(s.id)
            player.next()
        }
    }

    /// 锁屏标题显示歌词：每 0.3 秒看一下当前句。
    private func startLyricTitleLoop() {
        Task { [weak self] in
            while true {
                // 没开这个功能或没在放时不用查得这么勤
                let active = self.map { $0.settings.lyricsInNowPlaying && $0.player.isPlaying } ?? false
                try? await Task.sleep(nanoseconds: active ? 300_000_000 : 2_000_000_000)
                guard let self else { return }
                guard self.settings.lyricsInNowPlaying, case .ready(let lines) = self.lyrics else {
                    if self.player.lyricLine != nil { self.player.lyricLine = nil }
                    continue
                }
                let i = LrcParser.activeIndex(lines, self.player.positionMs + self.lyricDelta)
                let text = i >= 0 ? lines[i].text.trimmingCharacters(in: .whitespaces) : ""
                self.player.lyricLine = text.isEmpty ? nil : text
            }
        }
    }

    // MARK: 睡眠定时

    var sleepAt: Date?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?

    /// 到点后不立刻停，等这首放完（设置里记住）
    var sleepFinishSong: Bool = UserDefaults.standard.bool(forKey: "sleep_finish_song") {
        didSet { UserDefaults.standard.set(sleepFinishSong, forKey: "sleep_finish_song") }
    }
    /// 睡眠定时是否在起作用（计时中，或已到点在等这首放完）
    var sleepActive: Bool { sleepAt != nil || player.stopAfterCurrent }

    /// 放完当前这首就停。
    func sleepAfterCurrentSong() {
        sleepTask?.cancel()
        sleepAt = nil
        player.stopAfterCurrent = true
        showToast("当前歌曲结束后停止")
    }

    /// 到点暂停；0 = 关闭。
    func setSleepTimer(minutes: Int) {
        sleepTask?.cancel()
        player.stopAfterCurrent = false
        guard minutes > 0 else { sleepAt = nil; showToast("已关闭睡眠定时"); return }
        let at = Date().addingTimeInterval(Double(minutes) * 60)
        sleepAt = at
        showToast("\(minutes) 分钟后停止播放")
        sleepTask = Task { [weak self] in
            // 按钟点算：App 被系统挂起时 sleep 会跟着停，不能只睡一觉
            while !Task.isCancelled, at > Date() {
                try? await Task.sleep(nanoseconds: UInt64(min(5, max(0.1, at.timeIntervalSinceNow)) * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            // 早就过点了（暂停后隔了很久才回来）：作废，不打断现在放的
            if Date().timeIntervalSince(at) > 60 { self.sleepAt = nil; return }
            if self.sleepFinishSong && self.player.isPlaying {
                self.sleepAt = nil
                self.player.stopAfterCurrent = true
                return
            }
            self.player.pause()
            self.sleepAt = nil
        }
    }

    // MARK: 喜欢 / 收藏

    /// 网易云歌曲用网易云的“喜欢”；其他来源存到本地“我的收藏”。
    func isLiked(_ s: Song) -> Bool {
        s.source == .netease && neteaseAccount != nil ? neteaseLiked.contains(s.id) : playlists.isFavorite(s)
    }

    func toggleLike(_ s: Song) {
        Haptics.toggle()
        guard s.source == .netease, neteaseAccount != nil else {
            let on = playlists.toggleFavorite(s)
            showToast(on ? "已加入我的收藏" : "已从我的收藏移除")
            return
        }
        let like = !isLiked(s)
        if like { neteaseLiked.insert(s.id) } else { neteaseLiked.remove(s.id) }
        Task {
            let ok = await netease.setLiked(s.id, like)
            if !ok {
                if like { neteaseLiked.remove(s.id) } else { neteaseLiked.insert(s.id) }
                showToast("操作失败")
            }
        }
    }

    // MARK: 歌词

    func loadLyrics(_ song: Song) {
        lyrics = .loading
        let alt = altSong[song.key]
        lyricOffset = lyricsRepo.offsetMs(alt ?? song)
        lyricShift = trialShift[song.key] ?? 0
        let word = settings.wordLyrics
        let online = settings.onlineLyrics
        Task {
            var b: LyricBundle?
            // 换源后用实际在放的那一版的歌词；B 站视频没有自己的歌词，还用原曲的
            if let alt, alt.source != .bili { b = await lyricsRepo.load(alt, allowOnline: online) }
            if b == nil { b = await lyricsRepo.load(song, allowOnline: online) }
            // 等歌词的时候切了歌，或者又换了源：这份作废
            var lines: [LyricLine] = []
            if let b { lines = await Task.detached { LrcParser.parseBundle(b, wordByWord: word) }.value }
            guard player.current?.key == song.key, altSong[song.key]?.key == alt?.key else { return }
            lyrics = lines.isEmpty ? .empty : .ready(lines)
        }
    }

    /// 正在放的实际是哪首（换源后是别的平台那首）：时间校准按它记。
    private var lyricSong: Song? { player.current.map { altSong[$0.key] ?? $0 } }

    /// 歌词时间和播放位置的总差值
    var lyricDelta: Int64 { lyricOffset + lyricShift }

    /// 重新找歌词，同时清掉这首的时间校准。
    func reloadLyrics() {
        guard let s = player.current, let l = lyricSong else { return }
        lyricsRepo.setOffsetMs(l, 0)
        Task {
            await lyricsRepo.clear(s)
            await lyricsRepo.clear(l)
            loadLyrics(s)
        }
    }

    func nudgeLyricOffset(_ delta: Int64) {
        guard let s = lyricSong else { return }
        lyricOffset += delta
        lyricsRepo.setOffsetMs(s, lyricOffset)
    }

    /// 清掉所有歌曲的时间校准。
    func clearAllLyricOffsets() {
        lyricsRepo.clearOffsets()
        lyricOffset = 0
        showToast("已清除所有歌词校准")
    }

    func resetLyricOffset() {
        guard let s = lyricSong else { return }
        lyricOffset = 0
        lyricsRepo.setOffsetMs(s, 0)
    }

    /// 把这一句对齐到当前播放位置。
    func alignLyricLine(_ line: LyricLine) {
        guard let s = lyricSong else { return }
        lyricOffset = line.timeMs - player.positionMs - lyricShift
        lyricsRepo.setOffsetMs(s, lyricOffset)
        showToast("已对齐到这一句")
    }

    // MARK: 首页

    @ObservationIgnored private var homeDay = ""
    /// 热门歌单在当天那一批的基础上又往后换了几批。
    @ObservationIgnored private var hotShift = 0
    /// 热门歌单分 8 批，每批 12 个，每天换一批。
    private static let hotBatches = 8

    /// 下拉刷新：热门歌单换下一批，其他内容照常刷新。
    func pullRefreshHome() {
        hotShift += 1
        refreshHome()
    }

    /// 回到前台：隔天了就换成今天的推荐。
    func becameActive() {
        // 刚启动还没加载过首页时不用管，启动流程自己会加载
        if !homeDay.isEmpty, homeDay != Self.today() { refreshHome() }
    }

    func refreshHome() {
        homeDay = Self.today()
        refreshNeteaseHome()
        refreshQQHome()
        refreshBiliHome()
    }

    private func refreshNeteaseHome() {
        let d = Self.today()
        let loggedIn = neteaseAccount != nil
        refresh(key: "netease_recpl_\(d)_\(loggedIn ? "u" : "g")", fetch: { try await self.netease.recommendPlaylists() }) { self.home.recommendPlaylists = $0 }
        refresh(key: "netease_top_\(d)", fetch: { try await self.netease.toplists() }) { self.home.toplists = $0 }
        refreshHotPlaylists()
        refresh(key: "netease_new_\(d)", fetch: { try await self.netease.newSongs() }) { self.home.newSongs = $0 }
        if loggedIn {
            refresh(key: "netease_daily_\(d)", fetch: { try await self.netease.dailyRecommend() }) { self.home.neteaseDaily = $0 }
            refresh(key: "netease_playlists", fetch: { try await self.netease.userPlaylists() }) { self.home.neteasePlaylists = $0 }
        } else {
            home.neteaseDaily = .idle
            home.neteasePlaylists = .idle
        }
    }

    private func refreshHotPlaylists() {
        let now = Date()
        let day = Int((now.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: now))) / 86400)
        let shift = hotShift
        let batch = (day + shift) % Self.hotBatches
        let key = "netease_hot_\(Self.today())"
        Task {
            // 已经显示着的先留着，新的一批到了再换
            var shown = home.hotPlaylists.value
            if shown == nil { shown = await listCache.get(key) }
            home.hotPlaylists = shown.map { .done($0) } ?? .loading
            do {
                let v = try await netease.hotPlaylists(batch: batch)
                // 连着下拉时，只认最后一次
                guard shift == hotShift else { return }
                if v != shown { home.hotPlaylists = .done(v) }
                // 只存当天的那一批，重新打开时先看到的就和随后加载的一致
                if shift == 0 { await listCache.put(key, v) }
            } catch {
                if shown == nil, shift == hotShift { home.hotPlaylists = .failed(error.localizedDescription) }
            }
        }
    }

    private func refreshQQHome() {
        guard qqAccount != nil else {
            home.qqRadar = .idle
            home.qqPlaylists = .idle
            return
        }
        refresh(key: "qq_radar_\(Self.today())", fetch: { try await self.qq.radarRecommend() }) { self.home.qqRadar = $0 }
        refresh(key: "qq_playlists", fetch: { try await self.qq.userPlaylists() }) { self.home.qqPlaylists = $0 }
    }

    private func refreshBiliHome() {
        // 不按天分开存：偶尔被风控拦下时，还能显示上一次的榜单
        refresh(key: "bili_ranking", fetch: { try await self.bili.musicHot() }) { self.home.biliHot = $0 }
        guard biliAccount != nil else { home.biliPlaylists = .idle; return }
        refresh(key: "bili_playlists", fetch: { try await self.bili.userPlaylists() }) { self.home.biliPlaylists = $0 }
    }

    /// 全部云端歌单（我的页 / 曲库用）
    var cloudPlaylists: [CloudPlaylist] {
        (home.neteasePlaylists.value ?? []) + (home.qqPlaylists.value ?? []) + (home.biliPlaylists.value ?? [])
    }

    /// 先显示缓存，再联网刷新；联网失败而有缓存时保留缓存。
    private func refresh<T: Codable & Equatable>(key: String, fetch: @escaping () async throws -> T, set: @escaping (Load<T>) -> Void) {
        Task {
            let cached: T? = await listCache.get(key)
            set(cached.map { .done($0) } ?? .loading)
            do {
                let v = try await fetch()
                if v != cached { set(.done(v)) }
                await listCache.put(key, v)
            } catch {
                if cached == nil { set(.failed(error.localizedDescription)) }
            }
        }
    }

    static func today() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        return f.string(from: Date())
    }

    // MARK: 详情页

    func openPlaylist(_ p: CloudPlaylist, force: Bool = false) {
        let key = playlistKey(p)
        if !force, case .done = playlistPages[key] { return }
        Task {
            let cached: [Song]? = await listCache.get(key)
            if let cached { playlistPages[key] = .done(cached) } else { playlistPages[key] = .loading }
            do {
                let songs = try await tracks(of: p)
                playlistPages[key] = .done(songs)
                await listCache.put(key, songs)
            } catch {
                if cached == nil { playlistPages[key] = .failed(error.localizedDescription) }
            }
        }
    }

    private func tracks(of p: CloudPlaylist) async throws -> [Song] {
        switch p.source {
        case .netease: return try await netease.playlistTracks(p.id)
        case .qq: return try await qq.playlistTracks(p.id)
        case .bili: return try await bili.playlistTracks(p.id)
        case .local: return []
        }
    }

    func playlistKey(_ p: CloudPlaylist) -> String { "\(p.source.rawValue)_pl_\(p.id)" }

    func openArtist(_ source: SongSource, _ id: String, force: Bool = false) {
        let key = "\(source.rawValue):\(id)"
        if !force, case .done = artistPages[key] { return }
        artistPages[key] = .loading
        Task {
            do {
                let page: ArtistPage
                switch source {
                case .netease: page = try await netease.artistPage(id)
                case .qq: page = try await qq.artistPage(id)
                case .bili: page = try await bili.artistPage(id)
                case .local: throw HTTPError.message("本地歌曲没有歌手页")
                }
                artistPages[key] = .done(page)
            } catch {
                artistPages[key] = .failed(error.localizedDescription)
            }
        }
    }

    func openAlbum(_ source: SongSource, _ id: String, force: Bool = false) {
        let key = "\(source.rawValue):\(id)"
        if !force, case .done = albumPages[key] { return }
        albumPages[key] = .loading
        Task {
            do {
                let page: AlbumPage
                switch source {
                case .netease: page = try await netease.albumPage(id)
                case .qq: page = try await qq.albumPage(id)
                case .bili: page = try await bili.albumPage(id)
                case .local: throw HTTPError.message("本地歌曲没有专辑页")
                }
                albumPages[key] = .done(page)
            } catch {
                albumPages[key] = .failed(error.localizedDescription)
            }
        }
    }

    /// 歌曲上没有歌手 ID（老缓存）时，按名字搜第一个匹配的歌手。
    func openArtistByName(_ song: Song) {
        if let id = song.artistId { push(.artist(song.source, id, song.artist)); return }
        let first = song.artist.components(separatedBy: CharacterSet(charactersIn: "/、")).first?.trimmingCharacters(in: .whitespaces) ?? song.artist
        Task {
            var list: [Artist] = []
            switch song.source {
            case .qq: list = (try? await qq.searchArtists(first, limit: 5)) ?? []
            case .bili: list = (try? await bili.searchUsers(first, limit: 5)) ?? []
            default: list = (try? await netease.searchArtists(first, limit: 5)) ?? []
            }
            let a = list.first { $0.name.caseInsensitiveCompare(first) == .orderedSame } ?? list.first
            if let a { push(.artist(a.source, a.id, a.name)) } else { showToast("没找到这位歌手") }
        }
    }

    // MARK: 本地音乐

    /// 曲库里的歌：下载的（新下的在前）+ 导入的本地文件
    var librarySongs: [Song] {
        downloads.items.sorted { $0.atMs > $1.atMs }.map(\.song) + localSongs
    }

    /// 从曲库删除：本地文件删文件，下载的删下载
    func deleteFromLibrary(_ song: Song) {
        if song.isLocal { deleteLocal(song) } else { downloads.delete(song.key) }
    }

    /// 扫描途中又要求扫描（比如刚导入完）：扫完再来一遍，不漏掉新文件
    @ObservationIgnored private var rescanAgain = false

    func rescanLibrary() {
        guard !scanning else { rescanAgain = true; return }
        scanning = true
        Task {
            repeat {
                rescanAgain = false
                localSongs = await library.scan()
            } while rescanAgain
            scanning = false
        }
    }

    func importFiles(_ urls: [URL]) {
        Task {
            let n = await Task.detached { LocalLibrary.importItems(urls) }.value
            showToast(n > 0 ? "已导入 \(n) 首" : "没有找到可导入的音频文件")
            rescanLibrary()
        }
    }

    func deleteLocal(_ song: Song) {
        Task {
            await library.delete(song)
            localSongs.removeAll { $0.key == song.key }
        }
    }

    // MARK: 下载

    func download(_ songs: [Song]) {
        let n = downloads.enqueue(songs)
        showToast(n > 0 ? "已加入下载队列（\(n) 首）" : "这些歌已经下载过了")
    }

    // MARK: 登录

    func logout(_ source: SongSource) {
        Task {
            switch source {
            case .netease:
                await netease.logout()
                await listCache.clear(prefix: "netease_")
                await syncNeteaseAccount()
            case .qq:
                await qq.logout()
                await listCache.clear(prefix: "qq_")
                await syncQQAccount()
            case .bili:
                await bili.logout()
                await listCache.clear(prefix: "bili_playlists")
                await syncBiliAccount()
            case .local: break
            }
            refreshHome()
        }
    }

    func syncAccount(_ source: SongSource) async {
        switch source {
        case .netease: await syncNeteaseAccount()
        case .qq: await syncQQAccount()
        case .bili: await syncBiliAccount()
        case .local: break
        }
    }
}

// MARK: - 收听记录

struct PlayRecord: Codable {
    var song: Song
    var atMs: Int64
    var listenedMs: Int64
    var completed: Bool
}

/// 收听记录：只保存在本机，每行一条 JSON，追加写入。
actor HistoryStore {
    private let file = AppDirs.support.appendingPathComponent("history.jsonl")

    func append(_ r: PlayRecord) {
        guard var line = try? JSONEncoder().encode(r) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: file) {
            h.seekToEndOfFile()
            h.write(line)
            try? h.close()
        } else {
            try? line.write(to: file)
        }
    }

    func all() -> [PlayRecord] {
        guard let d = try? Data(contentsOf: file) else { return [] }
        let dec = JSONDecoder()
        return d.split(separator: 0x0A).compactMap { try? dec.decode(PlayRecord.self, from: Data($0)) }
    }

    /// 最近播放（去重，最新在前）。
    func recentSongs(limit: Int = 100) -> [Song] {
        // 每次切歌都会调用：只读文件末尾一段，记录多了也不变慢
        guard let h = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 1_000_000 ? size - 1_000_000 : 0)
        let tail = (try? h.readToEnd()) ?? Data()
        let dec = JSONDecoder()
        var seen = Set<String>()
        var out: [Song] = []
        for line in tail.split(separator: 0x0A).reversed() {
            guard let r = try? dec.decode(PlayRecord.self, from: Data(line)), !seen.contains(r.song.key) else { continue }
            seen.insert(r.song.key)
            out.append(r.song)
            if out.count >= limit { break }
        }
        return out
    }

    func clear() { try? FileManager.default.removeItem(at: file) }
}

/// 云端列表的离线副本：重启后立即显示，后台再刷新。
actor ListCache {
    private let dir = AppDirs.sub(AppDirs.support, "cloud_lists")

    private func url(_ key: String) -> URL {
        dir.appendingPathComponent(key.replacingOccurrences(of: "[^A-Za-z0-9_.-]", with: "_", options: .regularExpression) + ".json")
    }

    func get<T: Decodable>(_ key: String) -> T? {
        guard let d = try? Data(contentsOf: url(key)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    func put<T: Encodable>(_ key: String, _ v: T) {
        if let d = try? JSONEncoder().encode(v) { try? d.write(to: url(key), options: .atomic) }
    }

    /// 按天存的列表（每日推荐、榜单等）只留当天的，以前一直没删过。
    func pruneDaily(today: String) {
        let daily = ["netease_recpl_", "netease_top_", "netease_hot_", "netease_new_", "netease_daily_", "qq_radar_", "bili_hot_"]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files {
            let n = f.lastPathComponent
            if daily.contains(where: { n.hasPrefix($0) }), !n.contains(today) { try? FileManager.default.removeItem(at: f) }
        }
    }

    func clear(prefix: String) {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.lastPathComponent.hasPrefix(prefix) { try? FileManager.default.removeItem(at: f) }
    }

    func clearAll() {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files { try? FileManager.default.removeItem(at: f) }
    }
}
