import Foundation

/// LRCLIB（lrclib.net）开放歌词库。请求里只有歌名、歌手、专辑和时长。
enum LrclibClient {
    private static let userAgent = "Klang-iOS (https://github.com/gwj0323/klang-ios)"

    static func fetchSynced(title: String, artist: String, album: String, durationMs: Int64) async throws -> String? {
        let t = title.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        let durSec = Double(durationMs) / 1000
        if !artist.isBlank && durSec > 0 {
            var url = "https://lrclib.net/api/get?track_name=\(t.formEncoded)&artist_name=\(artist.formEncoded)"
            if !album.isBlank { url += "&album_name=\(album.formEncoded)" }
            url += "&duration=\(Int(durSec.rounded()))"
            if let body = try await get(url), let o = JSONUtil.parse(body), let s = synced(o) { return s }
        }
        var search = "https://lrclib.net/api/search?track_name=\(t.formEncoded)"
        if !artist.isBlank { search += "&artist_name=\(artist.formEncoded)" }
        guard let body = try await get(search), let arr = JSONUtil.parseArray(body) else { return nil }
        var best: String?
        var bestDiff = Double.greatestFiniteMagnitude
        for case let e as JSON in arr {
            guard let s = synced(e) else { continue }
            guard SourceMatch.norm(e.str("trackName") ?? "") == SourceMatch.norm(t) else { continue }
            let d = e.double("duration")
            // 时长不明的排在最后
            let diff = (durSec <= 0 || d <= 0) ? 3 : abs(d - durSec)
            if diff > 3 { continue }
            if diff < bestDiff { best = s; bestDiff = diff }
        }
        return best
    }

    private static func synced(_ e: JSON) -> String? {
        if e.bool("instrumental") { return nil }
        guard let s = e["syncedLyrics"] as? String, !s.isBlank else { return nil }
        return s
    }

    private static func get(_ url: String) async throws -> Data? {
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 10)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, rsp) = try await URLSession.shared.data(for: req)
        let code = (rsp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard (200..<300).contains(code) else { throw HTTPError.status(code) }
        return data
    }
}

/// 歌词来源：网易云曲目用平台歌词；本地歌曲先在网易云按歌名歌手时长匹配，再退到 LRCLIB。
/// 结果缓存在应用私有目录；每首歌的时间偏移也存在这里。
actor LyricsRepository {
    /// 每次现取：清缓存会把目录删掉，得能重新建出来
    private var dir: URL { AppDirs.sub(AppDirs.support, "lyrics") }
    private let offsets = UserDefaults(suiteName: "lyric_offsets") ?? .standard
    private var misses: Set<String> = []
    private let netease: NeteaseApi
    private let qq: QQMusicApi

    init(netease: NeteaseApi, qq: QQMusicApi) {
        self.netease = netease
        self.qq = qq
    }

    private func file(_ song: Song) -> URL {
        let safe = song.key.replacingOccurrences(of: "[^A-Za-z0-9_.-]", with: "_", options: .regularExpression)
        // 靠搜索匹配来的歌词，0.2.18 以前可能配错歌，换个文件名让它们重新找
        return dir.appendingPathComponent(safe + (song.source == .netease ? ".json" : ".v2.json"))
    }

    func load(_ song: Song, allowOnline: Bool) async -> LyricBundle? {
        let f = file(song)
        if let data = try? Data(contentsOf: f), let b = try? JSONDecoder().decode(LyricBundle.self, from: data), !b.isEmpty {
            return b
        }
        // 本地歌曲：先找同名 .lrc
        if song.isLocal, let text = LocalLibrary.sidecarLyrics(song), !text.isBlank {
            return LyricBundle(lrc: text)
        }
        if (song.isLocal && !allowOnline) || misses.contains(song.key) { return nil }
        let bundle: LyricBundle?
        do {
            switch song.source {
            case .netease: bundle = try await netease.lyrics(song.id)
            case .qq:
                let b = try? await qq.lyrics(song.id)
                bundle = (b?.isEmpty == false) ? b : try await fetchForLocal(song)
            case .bili:
                // B 站视频没有歌词：按解析出的歌名、歌手去匹配（专辑名是 UP 主，不参与）
                var s = song
                s.album = ""
                bundle = try await fetchForLocal(s)
            case .local:
                bundle = try await fetchForLocal(song)
            }
        } catch {
            return nil
        }
        if let bundle, !bundle.isEmpty {
            if let data = try? JSONEncoder().encode(bundle) { try? data.write(to: f) }
            return bundle
        }
        misses.insert(song.key)
        return nil
    }

    /// 先在网易云按歌名 + 歌手搜，再退到 LRCLIB。
    private func fetchForLocal(_ song: Song) async throws -> LyricBundle? {
        let q = [song.title, song.artist].filter { !$0.isBlank }.joined(separator: " ")
        if let hits = try? await netease.search(q, limit: 10) {
            for h in Self.matches(song, in: hits).prefix(2) {
                if let b = try? await netease.lyrics(h.id), !b.isEmpty { return b }
            }
        }
        return try await LrclibClient.fetchSynced(title: song.title, artist: song.artist, album: song.album, durationMs: song.durationMs)
            .map { LyricBundle(lrc: $0) }
    }

    /// 搜索结果里能确认是同一首的：歌名必须相同，时长差 3 秒内；歌手对得上的排前面。
    /// 歌手对不上（B 站的歌手可能是 UP 主）时，时长要几乎一样才算。宁可没有歌词，也不放别的歌的。
    private static func matches(_ song: Song, in hits: [Song]) -> [Song] {
        let title = SourceMatch.norm(song.title)
        guard !title.isEmpty else { return [] }
        let artists = SourceMatch.artistSet(song.artist)
        func diff(_ h: Song) -> Int64? {
            song.durationMs > 0 && h.durationMs > 0 ? abs(h.durationMs - song.durationMs) : nil
        }
        func sameArtist(_ h: Song) -> Bool {
            let a = h.artist.lowercased()
            return artists.contains { a.contains($0) }
        }
        let ok = hits.filter { h in
            guard SourceMatch.norm(h.title) == title else { return false }
            guard let d = diff(h) else { return sameArtist(h) }
            return d <= (sameArtist(h) ? 3000 : 1000)
        }
        return ok.filter(sameArtist).sorted { (diff($0) ?? 3000) < (diff($1) ?? 3000) }
            + ok.filter { !sameArtist($0) }.sorted { (diff($0) ?? 3000) < (diff($1) ?? 3000) }
    }

    func clear(_ song: Song) {
        misses.remove(song.key)
        try? FileManager.default.removeItem(at: file(song))
    }

    nonisolated func offsetMs(_ song: Song) -> Int64 {
        Int64(UserDefaults(suiteName: "lyric_offsets")?.integer(forKey: song.key) ?? 0)
    }

    nonisolated func clearOffsets() {
        UserDefaults(suiteName: "lyric_offsets")?.removePersistentDomain(forName: "lyric_offsets")
    }

    nonisolated func setOffsetMs(_ song: Song, _ ms: Int64) {
        let d = UserDefaults(suiteName: "lyric_offsets")
        if ms == 0 { d?.removeObject(forKey: song.key) } else { d?.set(Int(ms), forKey: song.key) }
    }
}
