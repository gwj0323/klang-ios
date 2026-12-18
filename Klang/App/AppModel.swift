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
    let settings = Settings.shared
    let player = Player()
    @ObservationIgnored let netease: NeteaseApi
    @ObservationIgnored let lyricsRepo: LyricsRepository
    @ObservationIgnored let history = HistoryStore()
    @ObservationIgnored let listCache = ListCache()

    var home = HomeState()
    /// 当前标签和各标签的导航栈
    var tab: AppTab = .home
    var paths: [AppTab: [Route]] = [:]
    var nowPlayingOpen = false

    func push(_ r: Route) {
        nowPlayingOpen = false
        paths[tab, default: []].append(r)
    }
    var neteaseAccount: NeteaseAccount?
    var neteaseLiked: Set<String> = []
    var recent: [Song] = []
    var lyrics: LyricsState = .none
    var lyricOffset: Int64 = 0
    var toast: String?

    /// 打开的歌单 / 歌手 / 专辑页的数据（按 来源:ID 存）
    var playlistPages: [String: Load<[Song]>] = [:]
    var artistPages: [String: Load<ArtistPage>] = [:]
    var albumPages: [String: Load<AlbumPage>] = [:]

    init() {
        let n = NeteaseApi()
        netease = n
        lyricsRepo = LyricsRepository(netease: n)
        player.resolver = { [weak self] song in await self?.resolve(song) }
        player.artworkProvider = { song in await ImageLoader.shared.image(song.coverUrl, size: 600) }
        player.onSongChange = { [weak self] prev, song, listened in
            self?.songChanged(prev: prev, song: song, listenedMs: listened)
        }
        player.onNearEnd = { [weak self] song in self?.continuePlaying(after: song) }
        Task { await bootstrap() }
    }

    private func bootstrap() async {
        neteaseAccount = await netease.account
        recent = await history.recentSongs()
        if let s = player.current { loadLyrics(s) }
        refreshHome()
        await netease.verifyLogin()
        await syncNeteaseAccount()
    }

    func syncNeteaseAccount() async {
        let acc = await netease.account
        let changed = acc != neteaseAccount
        neteaseAccount = acc
        let liked = await netease.liked
        neteaseLiked = liked ?? []
        if changed { refreshHome() }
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
        switch song.source {
        case .netease:
            guard let info = await netease.streamInfo(song.id, quality: settings.neteaseQuality),
                  let url = URL(string: info.url) else { return nil }
            return ResolvedStream(url: url, headers: ["Referer": "https://music.163.com/", "User-Agent": NeteaseClient.userAgent])
        case .local:
            guard let p = song.localPath else { return nil }
            return ResolvedStream(url: AppDirs.support.appendingPathComponent(p))
        case .qq, .bili:
            return nil
        }
    }

    func play(_ songs: [Song], _ index: Int) { player.play(songs, startAt: index) }

    private func songChanged(prev: Song?, song: Song?, listenedMs: Int64) {
        if let prev, listenedMs > 5000 {
            let done = prev.durationMs > 0 && Double(listenedMs) >= Double(prev.durationMs) * 0.8
            Task {
                await history.append(PlayRecord(song: prev, atMs: Int64(Date().timeIntervalSince1970 * 1000), listenedMs: listenedMs, completed: done))
                recent = await history.recentSongs()
            }
        }
        if let song {
            if !recent.contains(where: { $0.key == song.key }) || recent.first?.key != song.key {
                recent.removeAll { $0.key == song.key }
                recent.insert(song, at: 0)
            }
            loadLyrics(song)
        } else {
            lyrics = .none
        }
    }

    /// 队列快播完：私人 FM 补歌，或按设置自动续播相似歌曲。
    private func continuePlaying(after song: Song) {
        Task {
            if player.fmActive {
                let more = await netease.personalFm()
                player.append(more)
                return
            }
            guard settings.autoContinue, !song.isLocal, player.repeatMode == .off else { return }
            var more: [Song] = []
            if song.source == .netease {
                more = await netease.similarSongs(song.id)
                if more.isEmpty, let a = song.artistId { more = await netease.artistTopSongs(a) }
            }
            let have = Set(player.queue.map(\.key))
            player.append(Array(more.filter { !$0.unavailable && !have.contains($0.key) }.shuffled().prefix(15)))
        }
    }

    func startPersonalFm() {
        Task {
            let songs = await netease.personalFm()
            guard !songs.isEmpty else { showToast("私人 FM 暂时没有内容"); return }
            player.play(songs)
            player.fmActive = true
        }
    }

    func fmTrashCurrent() {
        guard let s = player.current else { return }
        Task {
            _ = await netease.fmTrash(s.id)
            player.next()
        }
    }

    // MARK: 睡眠定时

    var sleepAt: Date?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?

    /// 到点暂停；0 = 关闭。
    func setSleepTimer(minutes: Int) {
        sleepTask?.cancel()
        guard minutes > 0 else { sleepAt = nil; showToast("已关闭睡眠定时"); return }
        let at = Date().addingTimeInterval(Double(minutes) * 60)
        sleepAt = at
        showToast("\(minutes) 分钟后暂停播放")
        sleepTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.player.pause()
            self.sleepAt = nil
        }
    }

    // MARK: 喜欢

    func isLiked(_ s: Song) -> Bool { s.source == .netease && neteaseLiked.contains(s.id) }

    func toggleLike(_ s: Song) {
        guard s.source == .netease else { return }
        guard neteaseAccount != nil else { showToast("登录网易云音乐后才能收藏到“我喜欢”"); return }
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
        lyricOffset = lyricsRepo.offsetMs(song)
        let word = settings.wordLyrics
        let online = settings.onlineLyrics
        Task {
            let b = await lyricsRepo.load(song, allowOnline: online)
            guard player.current?.key == song.key else { return }
            if let b {
                let lines = LrcParser.parseBundle(b, wordByWord: word)
                lyrics = lines.isEmpty ? .empty : .ready(lines)
            } else {
                lyrics = .empty
            }
        }
    }

    func nudgeLyricOffset(_ delta: Int64) {
        guard let s = player.current else { return }
        lyricOffset += delta
        lyricsRepo.setOffsetMs(s, lyricOffset)
    }

    func resetLyricOffset() {
        guard let s = player.current else { return }
        lyricOffset = 0
        lyricsRepo.setOffsetMs(s, 0)
    }

    /// 长按正在唱的那句：把这一句对齐到当前播放位置。
    func alignLyricLine(_ line: LyricLine) {
        guard let s = player.current else { return }
        lyricOffset = line.timeMs - player.positionMs
        lyricsRepo.setOffsetMs(s, lyricOffset)
        showToast("已对齐到这一句")
    }

    // MARK: 首页

    func refreshHome() {
        let d = Self.today()
        let loggedIn = neteaseAccount != nil
        refresh(key: "netease_recpl_\(d)_\(loggedIn ? "u" : "g")", fetch: { try await self.netease.recommendPlaylists() }) { self.home.recommendPlaylists = $0 }
        refresh(key: "netease_top_\(d)", fetch: { await self.netease.toplists() }) { self.home.toplists = $0 }
        refresh(key: "netease_hot_\(d)", fetch: { try await self.netease.hotPlaylists() }) { self.home.hotPlaylists = $0 }
        refresh(key: "netease_new_\(d)", fetch: { try await self.netease.newSongs() }) { self.home.newSongs = $0 }
        if loggedIn {
            refresh(key: "netease_daily_\(d)", fetch: { try await self.netease.dailyRecommend() }) { self.home.neteaseDaily = $0 }
            refresh(key: "netease_playlists", fetch: { try await self.netease.userPlaylists() }) { self.home.neteasePlaylists = $0 }
        } else {
            home.neteaseDaily = .idle
            home.neteasePlaylists = .idle
        }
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
        let key = "\(p.source.rawValue)_pl_\(p.id)"
        if !force, case .done = playlistPages[key] { return }
        Task {
            let cached: [Song]? = await listCache.get(key)
            if let cached { playlistPages[key] = .done(cached) } else { playlistPages[key] = .loading }
            do {
                let songs: [Song]
                switch p.source {
                case .netease: songs = try await netease.playlistTracks(p.id)
                default: songs = []
                }
                playlistPages[key] = .done(songs)
                await listCache.put(key, songs)
            } catch {
                if cached == nil { playlistPages[key] = .failed(error.localizedDescription) }
            }
        }
    }

    func playlistKey(_ p: CloudPlaylist) -> String { "\(p.source.rawValue)_pl_\(p.id)" }

    func openArtist(_ source: SongSource, _ id: String, force: Bool = false) {
        let key = "\(source.rawValue):\(id)"
        if !force, case .done = artistPages[key] { return }
        artistPages[key] = .loading
        Task {
            do { artistPages[key] = .done(try await netease.artistPage(id)) } catch { artistPages[key] = .failed(error.localizedDescription) }
        }
    }

    func openAlbum(_ source: SongSource, _ id: String, force: Bool = false) {
        let key = "\(source.rawValue):\(id)"
        if !force, case .done = albumPages[key] { return }
        albumPages[key] = .loading
        Task {
            do { albumPages[key] = .done(try await netease.albumPage(id)) } catch { albumPages[key] = .failed(error.localizedDescription) }
        }
    }

    // MARK: 登录

    func logoutNetease() {
        Task {
            await netease.logout()
            await listCache.clear(prefix: "netease_")
            await syncNeteaseAccount()
            refreshHome()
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
        var seen = Set<String>()
        var out: [Song] = []
        for r in all().reversed() where !seen.contains(r.song.key) {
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

    func clear(prefix: String) {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.lastPathComponent.hasPrefix(prefix) { try? FileManager.default.removeItem(at: f) }
    }
}
