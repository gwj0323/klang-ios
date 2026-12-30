import Foundation

struct NeteaseAccount: Hashable {
    var userId: Int64
    var nickname: String
    var avatarUrl: String
}

struct StreamInfo {
    var url: String
    var level: String
    var type: String
    var bitrate: Int
    /// 会员歌给的只是 30 秒左右的试听片段
    var trial: Bool = false
    /// 试听片段从整首歌的哪里开始
    var trialStartMs: Int64 = 0
}

/// 网易云业务层，对应安卓版 NeteaseApi：登录、喜欢、歌单、推荐、搜索、音源、歌词、评论、私人 FM。
actor NeteaseApi {
    private static let keyCookies = "netease_cookies"
    private let client = NeteaseClient()
    private let defaults = UserDefaults.standard

    private(set) var account: NeteaseAccount?
    /// “我喜欢的音乐”里的歌曲 ID；nil = 还没取到。
    private(set) var liked: Set<String>?

    var isLoggedIn: Bool { account != nil }

    nonisolated let qualities = [
        Quality(key: "standard", label: "标准 128k"),
        Quality(key: "higher", label: "极高 320k"),
        Quality(key: "lossless", label: "无损 FLAC"),
        Quality(key: "hires", label: "Hi-Res 无损"),
        Quality(key: "jymaster", label: "超清母带"),
    ]
    private let levelOrder = ["jymaster", "hires", "lossless", "higher", "standard"]

    init() {
        if let json = SecureStore.get(Self.keyCookies),
           let obj = JSONUtil.parse(Data(json.utf8)) {
            var map: [String: String] = [:]
            for (k, v) in obj { if let s = v as? String { map[k] = s } }
            if map["MUSIC_U"] != nil {
                client.setCookies(map)
                let uid = Int64(defaults.integer(forKey: "netease_uid"))
                if uid != 0 {
                    account = NeteaseAccount(
                        userId: uid,
                        nickname: defaults.string(forKey: "netease_nick") ?? "",
                        avatarUrl: defaults.string(forKey: "netease_avatar") ?? ""
                    )
                }
            }
        }
        let c = client
        client.onCookiesChanged = {
            if UserDefaults.standard.integer(forKey: "netease_uid") != 0 {
                SecureStore.put(NeteaseApi.keyCookies, JSONUtil.string(c.getCookies()))
            }
        }
    }

    // MARK: 会话

    private func saveSession() {
        if let acc = account {
            SecureStore.put(Self.keyCookies, JSONUtil.string(client.getCookies()))
            defaults.set(Int(acc.userId), forKey: "netease_uid")
            defaults.set(acc.nickname, forKey: "netease_nick")
            defaults.set(acc.avatarUrl, forKey: "netease_avatar")
        } else {
            SecureStore.put(Self.keyCookies, nil)
            defaults.removeObject(forKey: "netease_uid")
            defaults.removeObject(forKey: "netease_nick")
            defaults.removeObject(forKey: "netease_avatar")
        }
    }

    private func call(_ path: String, _ payload: JSON = [:]) async throws -> JSON? {
        try await client.weapi(path, payload)
    }

    private func ok(_ r: JSON?) -> Bool { r?.int("code") == 200 }

    /// 启动后静默校验登录状态：网络失败保留本地登录态，只在服务端明确拒绝时登出。
    func verifyLogin() async {
        guard client.hasMusicU else { return }
        guard let res = try? await call("/weapi/w/nuser/account/get") else { return }
        let code = res.int("code")
        if code == 200, let profile = res.obj("profile") {
            await applyProfile(profile, res.obj("account"))
        } else if isLoggedIn && code == 301 && res.obj("profile") == nil {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let again = try? await call("/weapi/w/nuser/account/get") else { return }
            if again.int("code") == 301 && again.obj("profile") == nil { logout() }
            else if let p = again.obj("profile") { await applyProfile(p, again.obj("account")) }
        }
    }

    private func applyProfile(_ profile: JSON, _ acc: JSON?) async {
        var uid = profile.int64("userId")
        if uid == 0 { uid = acc?.int64("id") ?? 0 }
        account = uid != 0 ? NeteaseAccount(userId: uid, nickname: profile.str("nickname") ?? "网易云用户", avatarUrl: profile.str("avatarUrl") ?? "") : nil
        saveSession()
        if uid != 0 { try? await refreshLiked() }
    }

    func createQr() async throws -> QrCode? {
        if !isLoggedIn { client.resetCookies() }
        let res = try await call("/weapi/login/qrcode/unikey", ["type": 1])
        guard let key = res?.str("unikey") else { return nil }
        return QrCode(key: key, content: "https://music.163.com/login?codekey=\(key)")
    }

    /// 网易云的返回码：800 过期，801 等待扫码，802 待确认，803 成功。
    func pollQr(_ key: String) async -> QrPoll {
        let res: JSON?
        do { res = try await call("/weapi/login/qrcode/client/login", ["key": key, "type": 1]) } catch {
            return QrPoll(state: .error, message: error.localizedDescription, transient: true)
        }
        guard let res else { return QrPoll(state: .error, message: "网络不稳定", transient: true) }
        let msg = res.str("message") ?? ""
        switch res.int("code", -1) {
        case 801: return QrPoll(state: .waiting, message: msg)
        case 802: return QrPoll(state: .scanned, message: msg)
        case 800: return QrPoll(state: .expired, message: msg)
        case 803:
            if let c = res.str("cookie") { client.setCookies(NeteaseClient.parseCookieString(c)) }
            return (try? await finishLogin()) == true ? QrPoll(state: .success) : QrPoll(state: .error, message: "登录校验失败")
        default: return QrPoll(state: .error, message: msg)
        }
    }

    /// 粘贴 MUSIC_U 或整段 Cookie 登录。
    func loginWithCookie(_ input: String) async throws {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { throw HTTPError.message("请输入 Cookie 或 MUSIC_U") }
        if !raw.contains("=") { raw = "MUSIC_U=\(raw)" }
        let map = NeteaseClient.parseCookieString(raw)
        guard map["MUSIC_U"] != nil else { throw HTTPError.message("未找到 MUSIC_U") }
        client.resetCookies()
        client.setCookies(map)
        if try await !finishLogin() { throw HTTPError.message("Cookie 无效或已过期") }
    }

    private func finishLogin() async throws -> Bool {
        let res = try await call("/weapi/w/nuser/account/get")
        if ok(res), let profile = res?.obj("profile") {
            await applyProfile(profile, res?.obj("account"))
            return isLoggedIn
        }
        return false
    }

    func logout() {
        client.resetCookies()
        account = nil
        liked = nil
        saveSession()
    }

    // MARK: 喜欢

    func refreshLiked() async throws {
        guard let uid = account?.userId else { return }
        let res = try await call("/weapi/song/like/get", ["uid": String(uid)])
        guard ok(res) else { return }
        let ids = (res?.rawArr("ids") ?? []).compactMap { ($0 as? NSNumber)?.int64Value }.filter { $0 != 0 }
        liked = Set(ids.map(String.init))
    }

    /// 加入 / 移出“我喜欢的音乐”。
    func setLiked(_ songId: String, _ like: Bool) async -> Bool {
        guard isLoggedIn, Int64(songId) != nil else { return false }
        let res = try? await call("/weapi/radio/like", ["alg": "itembased", "trackId": songId, "like": like ? "true" : "false", "time": "3"])
        guard ok(res) else { return false }
        // 还没取到完整名单时不自己拼一份，免得其他红心都没了
        if var set = liked {
            if like { set.insert(songId) } else { set.remove(songId) }
            liked = set
        }
        return true
    }

    // MARK: 歌单 / 推荐 / 搜索

    func userPlaylists() async throws -> [CloudPlaylist] {
        guard let uid = account?.userId else { return [] }
        let res = try await call("/weapi/user/playlist", ["offset": "0", "limit": "200", "uid": String(uid)])
        guard ok(res), let res else { throw Self.listFailed(res) }
        return res.arr("playlist").compactMap { pl in
            let id = pl.int64("id")
            guard id != 0 else { return nil }
            return CloudPlaylist(
                source: .netease, id: String(id), name: pl.str("name") ?? "未命名歌单",
                trackCount: pl.int("trackCount"), coverUrl: Self.cover(pl.str("coverImgUrl"), 300),
                isLiked: pl.int("specialType") == 5
            )
        }
    }

    /// 推荐歌单（登录后按口味推荐，未登录也有通用推荐）。
    func recommendPlaylists(limit: Int = 30) async throws -> [CloudPlaylist] {
        let res = try await call("/weapi/personalized/playlist", ["limit": limit, "total": true, "n": 1000])
        guard ok(res), let res else { throw Self.listFailed(res) }
        return res.arr("result").compactMap { pl in
            let id = pl.int64("id")
            guard id != 0, let name = pl.str("name") else { return nil }
            return CloudPlaylist(source: .netease, id: String(id), name: name, trackCount: pl.int("trackCount"),
                                 coverUrl: Self.cover(pl.str("picUrl"), 300), subtitle: Self.playCountText(pl.int64("playCount")))
        }
    }

    /// 热门歌单（未登录可用）。这个榜变得很慢，只取最前面几个会一直是那些，所以分批取，batch 是第几批。
    func hotPlaylists(cat: String = "全部", limit: Int = 12, batch: Int = 0) async throws -> [CloudPlaylist] {
        let res = try await call("/weapi/playlist/list", ["cat": cat, "order": "hot", "limit": limit, "offset": batch * limit, "total": true])
        guard ok(res), let res, !res.arr("playlists").isEmpty else { throw Self.listFailed(res) }
        return res.arr("playlists").compactMap { pl in
            let id = pl.int64("id")
            guard id != 0, let name = pl.str("name") else { return nil }
            return CloudPlaylist(source: .netease, id: String(id), name: name, trackCount: pl.int("trackCount"),
                                 coverUrl: Self.cover(pl.str("coverImgUrl"), 300), subtitle: Self.playCountText(pl.int64("playCount")))
        }
    }

    /// 新歌速递。
    func newSongs(limit: Int = 30) async throws -> [Song] {
        let res = try await call("/weapi/v1/discovery/new/songs", ["areaId": 0, "total": true])
        guard ok(res), let res else { throw Self.listFailed(res) }
        return Self.parseSongs(Array(res.arr("data").prefix(limit)))
    }

    /// 官方排行榜：飙升榜、新歌榜、热歌榜、原创榜，各取封面和前三首。
    func toplists() async throws -> [CloudPlaylist] {
        let lists: [(Int64, String)] = [(19723756, "飙升榜"), (3779629, "新歌榜"), (3778678, "热歌榜"), (2884035, "原创榜")]
        var out: [CloudPlaylist?] = Array(repeating: nil, count: lists.count)
        await withTaskGroup(of: (Int, CloudPlaylist?).self) { group in
            for (i, item) in lists.enumerated() {
                group.addTask {
                    let res = try? await self.call("/weapi/v6/playlist/detail", ["id": String(item.0), "offset": "0", "total": "true", "limit": "3", "n": "3"])
                    guard let res, res.int("code") == 200, let pl = res.obj("playlist") else { return (i, nil) }
                    let top3 = pl.arr("tracks").prefix(3).enumerated().map { j, t -> String in
                        let ar = (t.arr("ar").isEmpty ? t.arr("artists") : t.arr("ar")).first?.str("name") ?? ""
                        return "\(j + 1). \(t.str("name") ?? "")" + (ar.isEmpty ? "" : " - \(ar)")
                    }
                    return (i, CloudPlaylist(source: .netease, id: String(item.0), name: pl.str("name") ?? item.1,
                                             trackCount: pl.int("trackCount"), coverUrl: Self.cover(pl.str("coverImgUrl"), 300),
                                             subtitle: top3.joined(separator: "\n")))
                }
            }
            for await (i, p) in group { out[i] = p }
        }
        let got = out.compactMap { $0 }
        if got.isEmpty { throw Self.listFailed(nil) }
        return got
    }

    /// 服务器报错和“真的没有内容”要分开：报错时界面保留上次的列表。
    private static func listFailed(_ r: JSON?) -> HTTPError { .message("网易云返回错误（\(r?.int("code") ?? -1)）") }

    static func playCountText(_ n: Int64) -> String {
        if n >= 100_000_000 { return String(format: "%.1f亿次播放", Double(n) / 100_000_000) }
        if n >= 10_000 { return "\(n / 10_000)万次播放" }
        if n > 0 { return "\(n)次播放" }
        return ""
    }

    func dailyRecommend() async throws -> [Song] {
        let res = try await call("/weapi/v3/discovery/recommend/songs")
        guard ok(res), let res else { throw Self.listFailed(res) }
        return Self.parseSongs(res.obj("data")?.arr("dailySongs") ?? [])
    }

    /// 歌单里的歌曲。缺的（超长歌单）再补查详情，每批 500 首。
    func playlistTracks(_ playlistId: String) async throws -> [Song] {
        guard Int64(playlistId) != nil else { return [] }
        let res = try await call("/weapi/v6/playlist/detail", ["id": playlistId, "offset": "0", "total": "true", "limit": "1000", "n": "1000"])
        guard ok(res), let res, let pl = res.obj("playlist") else { throw HTTPError.message("歌单加载失败") }
        let tracks = pl.arr("tracks")
        let ids = pl.arr("trackIds").map { $0.int64("id") }.filter { $0 != 0 }.prefix(5000)
        if ids.isEmpty { return Self.parseSongs(tracks) }

        var byId: [Int64: JSON] = [:]
        var privs = Self.privileges(res)
        for t in tracks { let id = t.int64("id"); if id != 0 { byId[id] = t } }
        let missing = ids.filter { byId[$0] == nil }
        if !missing.isEmpty {
            var start = 0
            let arr = Array(missing)
            while start < arr.count {
                let batch = Array(arr[start..<min(start + 500, arr.count)])
                start += 500
                if let d = try? await trackDetail(batch) {
                    for s in d.arr("songs") { let id = s.int64("id"); if id != 0 { byId[id] = s } }
                    privs.merge(Self.privileges(d)) { _, n in n }
                }
            }
        }
        return Self.parseSongs(ids.compactMap { byId[$0] }, privs)
    }

    private func trackDetail(_ ids: [Int64]) async throws -> JSON? {
        let c = ids.map { ["id": String($0)] }
        return try await call("/weapi/v3/song/detail", ["c": JSONUtil.string(c)])
    }

    /// 搜索；失败抛错，和“搜到 0 首”区分开。
    func search(_ keyword: String, limit: Int = 50) async throws -> [Song] {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        if kw.isEmpty { return [] }
        let res = try await call("/weapi/search/get", ["s": kw, "type": "1", "limit": String(limit), "offset": "0"])
        guard ok(res), let res else { throw HTTPError.message("搜索失败（\(res?.int("code") ?? -1)）") }
        var songs = res.obj("result")?.arr("songs") ?? []
        if songs.isEmpty { return [] }
        // 搜索结果缺少专辑封面和版权信息，补一次详情
        var privs: [Int64: JSON] = [:]
        if let detail = try? await trackDetail(songs.map { $0.int64("id") }.filter { $0 != 0 }) {
            privs = Self.privileges(detail)
            var map: [Int64: JSON] = [:]
            for d in detail.arr("songs") { map[d.int64("id")] = d }
            songs = songs.map { s in
                guard let d = map[s.int64("id")] else { return s }
                var s = s
                if let al = d.obj("al") { s["al"] = al }
                if let ar = d["ar"] as? [Any] { s["ar"] = ar }
                if d.has("dt") { s["dt"] = d["dt"] }
                if d.has("fee") { s["fee"] = d["fee"] }
                if let n = d.obj("noCopyrightRcmd") { s["noCopyrightRcmd"] = n }
                return s
            }
        }
        return Self.parseSongs(songs, privs)
    }

    func songDetail(_ id: String) async throws -> Song? {
        guard let n = Int64(id), let d = try await trackDetail([n]) else { return nil }
        return Self.parseSongs(d.arr("songs"), Self.privileges(d)).first
    }

    private static func privileges(_ res: JSON?) -> [Int64: JSON] {
        var out: [Int64: JSON] = [:]
        for p in res?.arr("privileges") ?? [] { out[p.int64("id")] = p }
        return out
    }

    static func parseSongs(_ songs: [JSON], _ privs: [Int64: JSON] = [:]) -> [Song] {
        songs.compactMap { s in
            let id = s.int64("id")
            guard id != 0 else { return nil }
            let artists = s.arr("ar").isEmpty ? s.arr("artists") : s.arr("ar")
            let album = s.obj("al") ?? s.obj("album")
            let ms = s.has("dt") ? s.int64("dt") : s.int64("duration")
            let pic = album?.str("picUrl") ?? s.str("picUrl")
            let priv = s.obj("privilege") ?? privs[id]
            // fee：1 会员，4 需购买专辑，0 / 8 免费。下架 / 无版权只看歌曲本身
            let fee = s.has("fee") ? s.int("fee") : (priv?.int("fee") ?? 0)
            let unavailable = s.int("st") < 0 || s.obj("noCopyrightRcmd") != nil
            let firstArtist = artists.first?.int64("id") ?? 0
            let albumId = album?.int64("id") ?? 0
            return Song(
                source: .netease, id: String(id), title: s.str("name") ?? "未知曲目",
                artist: artists.compactMap { $0.str("name") }.joined(separator: " / "),
                album: album?.str("name") ?? "", durationMs: ms,
                coverUrl: cover(pic, 500),
                artistId: firstArtist != 0 ? String(firstArtist) : nil,
                cloudAlbumId: albumId != 0 ? String(albumId) : nil,
                vip: fee == 1 || fee == 4, unavailable: unavailable
            )
        }
    }

    // MARK: 歌手 / 专辑

    func artistPage(_ id: String) async throws -> ArtistPage {
        guard Int64(id) != nil else { throw HTTPError.message("歌手 ID 无效") }
        async let top = try? call("/weapi/artist/top/song", ["id": id])
        async let al = try? call("/weapi/artist/albums/\(id)", ["limit": 60, "offset": 0, "total": true])
        async let head = try? call("/weapi/artist/head/info/get", ["id": id])
        let a = await al ?? nil
        let t = await top ?? nil
        let h = (await head ?? nil)?.obj("data")?.obj("artist")
        if !ok(a) && !ok(t) { throw HTTPError.message("歌手信息加载失败") }
        let ao = a?.obj("artist")
        let pic = [h?.str("avatar"), ao?.str("picUrl"), ao?.str("img1v1Url")].compactMap { $0 }.first(where: { NetGuard.isNetease($0) })
        let artist = Artist(
            source: .netease, id: id, name: ao?.str("name") ?? h?.str("name") ?? "未知歌手",
            picUrl: pic.map { Self.thumb($0, 640) },
            songCount: (ao?.int("musicSize") ?? 0) > 0 ? ao!.int("musicSize") : (h?.int("musicSize") ?? 0),
            albumCount: (ao?.int("albumSize") ?? 0) > 0 ? ao!.int("albumSize") : (h?.int("albumSize") ?? 0),
            brief: (h?.str("briefDesc") ?? ao?.str("briefDesc") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
        return ArtistPage(artist: artist, hotSongs: Self.parseSongs(t?.arr("songs") ?? []),
                          albums: (a?.arr("hotAlbums") ?? []).compactMap { Self.parseAlbum($0) })
    }

    func artistTopSongs(_ id: String) async -> [Song] {
        guard Int64(id) != nil, let r = try? await call("/weapi/artist/top/song", ["id": id]), ok(r) else { return [] }
        return Self.parseSongs(r.arr("songs"))
    }

    func albumPage(_ id: String) async throws -> AlbumPage {
        guard Int64(id) != nil else { throw HTTPError.message("专辑 ID 无效") }
        let r = try await call("/weapi/v1/album/\(id)")
        guard ok(r), let r, let ao = r.obj("album"), let album = Self.parseAlbum(ao, cover: 640) else {
            throw HTTPError.message("专辑加载失败")
        }
        // 专辑曲目里的 al 常常没有封面，用专辑封面补上
        let songs = Self.parseSongs(r.arr("songs")).map { s -> Song in
            var s = s
            if s.coverUrl == nil { s.coverUrl = album.coverUrl.map { Self.thumb($0, 500) } }
            if s.cloudAlbumId == nil { s.cloudAlbumId = id }
            return s
        }
        return AlbumPage(album: album, songs: songs)
    }

    private static func parseAlbum(_ o: JSON, cover size: Int = 400) -> Album? {
        let id = o.int64("id")
        guard id != 0, let name = o.str("name") else { return nil }
        let ar = o.obj("artist") ?? o.arr("artists").first
        let arId = ar?.int64("id") ?? 0
        let t = o.int64("publishTime")
        var date = ""
        if t > 0 {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            date = f.string(from: Date(timeIntervalSince1970: Double(t) / 1000))
        }
        return Album(
            source: .netease, id: String(id), name: name, artist: ar?.str("name") ?? "",
            artistId: arId != 0 ? String(arId) : nil,
            coverUrl: cover(o.str("picUrl") ?? o.str("blurPicUrl"), size),
            publishDate: date, trackCount: o.int("size"),
            description: (o.str("description") ?? o.str("briefDesc") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    // MARK: 分类搜索 / 热搜 / 联想 / 相似

    func searchArtists(_ keyword: String, limit: Int = 30) async throws -> [Artist] {
        let r = try await call("/weapi/search/get", ["s": keyword, "type": "100", "limit": String(limit), "offset": "0"])
        guard ok(r), let r else { throw HTTPError.message("搜索失败") }
        return (r.obj("result")?.arr("artists") ?? []).compactMap { a in
            let id = a.int64("id")
            guard id != 0, let name = a.str("name") else { return nil }
            let pic = [a.str("picUrl"), a.str("img1v1Url")].compactMap { $0 }.first(where: { NetGuard.isNetease($0) })
            return Artist(source: .netease, id: String(id), name: name, picUrl: pic.map { Self.thumb($0, 300) },
                          songCount: a.int("musicSize"), albumCount: a.int("albumSize"))
        }
    }

    func searchPlaylists(_ keyword: String, limit: Int = 30) async throws -> [CloudPlaylist] {
        let r = try await call("/weapi/search/get", ["s": keyword, "type": "1000", "limit": String(limit), "offset": "0"])
        guard ok(r), let r else { throw HTTPError.message("搜索失败") }
        return (r.obj("result")?.arr("playlists") ?? []).compactMap { p in
            let id = p.int64("id")
            guard id != 0, let name = p.str("name") else { return nil }
            let sub = [p.obj("creator")?.str("nickname"), Self.playCountText(p.int64("playCount"))]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return CloudPlaylist(source: .netease, id: String(id), name: name, trackCount: p.int("trackCount"),
                                 coverUrl: Self.cover(p.str("coverImgUrl"), 300), subtitle: sub)
        }
    }

    func searchAlbums(_ keyword: String, limit: Int = 30) async throws -> [Album] {
        let r = try await call("/weapi/search/get", ["s": keyword, "type": "10", "limit": String(limit), "offset": "0"])
        guard ok(r), let r else { throw HTTPError.message("搜索失败") }
        return (r.obj("result")?.arr("albums") ?? []).compactMap { Self.parseAlbum($0, cover: 300) }
    }

    func hotSearches() async -> [String] {
        guard let r = try? await call("/weapi/hotsearchlist/get"), ok(r) else { return [] }
        return r.arr("data").compactMap { $0.str("searchWord") }
    }

    func suggest(_ keyword: String) async -> [String] {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty, let r = try? await call("/weapi/search/suggest/keyword", ["s": kw]), ok(r) else { return [] }
        return (r.obj("result")?.arr("allMatch") ?? []).compactMap { $0.str("keyword") }
    }

    func similarSongs(_ songId: String, limit: Int = 30) async -> [Song] {
        guard Int64(songId) != nil,
              let r = try? await call("/weapi/v1/discovery/simiSong", ["songid": songId, "limit": limit, "offset": 0]), ok(r) else { return [] }
        return Self.parseSongs(r.arr("songs"))
    }

    // MARK: 音源

    /// 按首选音质取地址，取不到依次降级。只接受网易云域名下的地址。
    func streamInfo(_ id: String, quality: String) async -> StreamInfo? {
        let levels: [String]
        if let start = levelOrder.firstIndex(of: quality) { levels = Array(levelOrder[start...]) } else { levels = ["lossless", "higher", "standard"] }
        for lvl in levels {
            let res: JSON
            do {
                guard let r = try await call("/weapi/song/enhance/player/url/v1", ["ids": [Int64(id) ?? 0], "level": lvl, "encodeType": "aac"]) else { continue }
                res = r
            } catch { return nil } // 网络不通，换低一档音质也一样，不逐档等超时
            let item = res.arr("data").first
            if res.int("code") == 200, let url = item?.str("url"), NetGuard.isNetease(url) {
                var level = item?.str("level") ?? lvl
                if level.count > 16 || !level.allSatisfy({ $0.isLetter || $0.isNumber }) { level = lvl }
                return StreamInfo(url: url, level: level, type: (item?.str("type") ?? "mp3").lowercased(), bitrate: item?.int("br") ?? 0,
                                  trial: item?.obj("freeTrialInfo") != nil,
                                  trialStartMs: (item?.obj("freeTrialInfo")?.int64("start") ?? 0) * 1000)
            }
        }
        return nil
    }

    // MARK: 歌词

    /// 普通 LRC、翻译、罗马音；逐字歌词（yrc）转成增强 LRC 单独放在 words 里。
    func lyrics(_ id: String) async throws -> LyricBundle {
        let res = try await call("/weapi/song/lyric/v1", ["id": id, "cp": false, "tv": 0, "lv": 0, "rv": 0, "kv": 0, "yv": 0, "ytv": 0, "yrv": 0])
        guard ok(res), let res else { return .empty }
        let yrc = res.obj("yrc")?.str("lyric") ?? ""
        return LyricBundle(
            lrc: res.obj("lrc")?.str("lyric") ?? "",
            trans: res.obj("tlyric")?.str("lyric") ?? "",
            roma: res.obj("romalrc")?.str("lyric") ?? "",
            words: yrc.isEmpty ? "" : Self.yrcToEnhancedLrc(yrc)
        )
    }

    // MARK: 评论 / 私人 FM

    func hotComments(_ songId: String, limit: Int = 30) async -> ([Comment], Int64)? {
        guard Int64(songId) != nil else { return nil }
        let rid = "R_SO_4_\(songId)"
        guard let res = try? await call("/weapi/v1/resource/hotcomments/\(rid)", ["rid": rid, "limit": String(limit), "offset": "0", "beforeTime": "0"]), ok(res) else { return nil }
        let list = res.arr("hotComments").map { c -> Comment in
            let user = c.obj("user")
            let replied = c.arr("beReplied").first
            return Comment(
                nickname: user?.str("nickname") ?? "",
                avatarUrl: Self.cover(user?.str("avatarUrl"), 96),
                content: c.str("content") ?? "",
                likes: c.int64("likedCount"),
                timeMs: c.int64("time"),
                replyTo: replied.map { "@\($0.obj("user")?.str("nickname") ?? "")：\($0.str("content") ?? "")" }
            )
        }
        let total = res.int64("total")
        return (list, total > 0 ? total : Int64(list.count))
    }

    func personalFm() async -> [Song] {
        guard isLoggedIn, let res = try? await call("/weapi/v1/radio/get"), ok(res) else { return [] }
        return Self.parseSongs(res.arr("data"))
    }

    func fmTrash(_ songId: String) async -> Bool {
        guard isLoggedIn, Int64(songId) != nil else { return false }
        return ok(try? await call("/weapi/radio/trash/add", ["alg": "RT", "songId": songId, "time": "25"]))
    }

    // MARK: 工具

    /// 网易云图片地址后加 ?param=宽y高 可直接取缩略图。
    static func thumb(_ url: String, _ size: Int) -> String {
        url.substringBefore("?") + "?param=\(size)y\(size)"
    }

    static func cover(_ url: String?, _ size: Int) -> String? {
        guard let url, NetGuard.isNetease(url) else { return nil }
        // 图片走 https（http 的封面在 iOS 上需要额外放行，统一换成 https 更省心）
        let u = url.hasPrefix("http://") ? "https://" + url.dropFirst(7) : url
        return thumb(u, size)
    }

    private static func ts(_ ms: Int64) -> String {
        String(format: "%02d:%02d.%03d", ms / 60_000, (ms / 1000) % 60, ms % 1000)
    }

    /// 网易云 yrc（[起,长](起,长,0)字…）转增强 LRC。
    static func yrcToEnhancedLrc(_ yrc: String) -> String {
        guard let lineRx = try? NSRegularExpression(pattern: #"^\[(\d+),(\d+)\](.*)$"#),
              let wordRx = try? NSRegularExpression(pattern: #"\((\d+),(\d+),-?\d+\)((?:(?!\(\d+,\d+,-?\d+\)).)*)"#) else { return "" }
        var out = ""
        for raw in yrc.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let ns = line as NSString
            guard let m = lineRx.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let start = Int64(ns.substring(with: m.range(at: 1))) ?? 0
            let body = ns.substring(with: m.range(at: 3))
            let bns = body as NSString
            let words = wordRx.matches(in: body, range: NSRange(location: 0, length: bns.length))
            if words.isEmpty { continue }
            out += "[\(ts(start))]"
            var lastEnd = start
            for w in words {
                let ws = Int64(bns.substring(with: w.range(at: 1))) ?? 0
                let wd = Int64(bns.substring(with: w.range(at: 2))) ?? 0
                out += "<\(ts(ws))>" + bns.substring(with: w.range(at: 3))
                lastEnd = ws + wd
            }
            out += "<\(ts(lastEnd))>\n"
        }
        return out
    }
}
