import Foundation
import CryptoKit

struct BiliAccount: Hashable {
    var mid: Int64
    var nickname: String
    var avatarUrl: String?
    var vip: Bool
}

/// 哔哩哔哩来源，对应安卓版 BiliApi：扫码登录、搜索（音乐区视频 / UP 主）、视频音频轨播放（AAC / Hi-Res 无损 / 杜比全景声）、
/// 收藏夹与稍后再看（当歌单）、UP 主页（当歌手页）、多 P 视频（当专辑，每 P 一首）、音乐区热门、相关推荐。
///
/// 请求统一带桌面浏览器 UA、Referer 和设备标识 buvid3（没有会被风控返回 -412）；
/// 搜索、播放地址、UP 投稿等接口需要 WBI 签名（密钥每 6 小时从 nav 接口取一次）。
actor BiliApi {
    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"
    static let toview = "toview"
    static let fav = "fav:"
    private static let keyCookies = "bili_cookies"
    private static let mixin = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
        37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4, 22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
    ]
    private static let bvRx = Rx("^BV[0-9A-Za-z]{10}$")

    private let session = manualCookieSession(timeout: 20)
    private let defaults = UserDefaults.standard
    private var cookies: [String: String] = [:]
    private(set) var account: BiliAccount?
    private var firstCid: [String: Int64] = [:]
    private var buvidChecked = false
    private var mixinKey: String?
    private var mixinAt = Date.distantPast

    nonisolated let qualities = [
        Quality(key: "standard", label: "标准 132k"),
        Quality(key: "higher", label: "高品质 192k"),
        Quality(key: "lossless", label: "Hi-Res 无损"),
        Quality(key: "dolby", label: "杜比全景声"),
    ]
    private let levels = ["dolby", "lossless", "higher", "standard"]

    var isLoggedIn: Bool { !(cookies["SESSDATA"] ?? "").isEmpty }

    init() {
        if let json = SecureStore.get(Self.keyCookies), let o = JSONUtil.parse(Data(json.utf8)) {
            for (k, v) in o { if let v = v as? String { cookies[k] = v } }
        }
        if !(cookies["SESSDATA"] ?? "").isEmpty {
            let nick = UserDefaults.standard.string(forKey: "bili_nick") ?? ""
            let avatar = UserDefaults.standard.string(forKey: "bili_avatar") ?? ""
            account = BiliAccount(mid: Int64(cookies["DedeUserID"] ?? "") ?? 0, nickname: nick.isEmpty ? "B 站用户" : nick,
                                  avatarUrl: avatar.isEmpty ? nil : avatar, vip: false)
        }
    }

    // MARK: 会话

    private func saveCookies() { SecureStore.put(Self.keyCookies, JSONUtil.string(cookies)) }

    private var cookieHeader: String { cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; ") }

    /// 发请求并记下服务端下发的 Cookie；HTTP 412（按 IP 限频）时等一下再试一次。
    private func request(_ url: String) async throws -> JSON {
        do { return try await requestOnce(url) } catch HTTPError.status(412) {
            try await Task.sleep(nanoseconds: 1_500_000_000)
            do { return try await requestOnce(url) } catch HTTPError.status(412) { throw HTTPError.message("B 站请求太频繁，请稍后再试") }
        }
    }

    private func requestOnce(_ urlString: String) async throws -> JSON {
        guard let url = URL(string: urlString) else { throw HTTPError.message("地址无效") }
        var r = URLRequest(url: url)
        r.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        // 不带 Origin：部分接口（UP 主投稿列表）带了 Origin 会被 412 风控
        if !cookies.isEmpty { r.setValue(cookieHeader, forHTTPHeaderField: "Cookie") }
        let (data, rsp) = try await session.data(for: r)
        var changed = false
        for c in setCookies(rsp, url) where !c.value.isEmpty && cookies[c.name] != c.value {
            cookies[c.name] = c.value
            changed = true
        }
        if changed { saveCookies() }
        let code = (rsp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 412 { throw HTTPError.status(412) }
        if !(200..<300).contains(code) && data.isEmpty { throw HTTPError.message("B 站服务器返回 \(code)") }
        guard let o = JSONUtil.parse(data) else { throw HTTPError.message("B 站返回了无法识别的数据") }
        return o
    }

    private static func enc(_ s: String) -> String { s.formEncoded }

    private static func query(_ params: [(String, String)]) -> String {
        params.map { "\(enc($0.0))=\(enc($0.1))" }.joined(separator: "&")
    }

    /// 设备标识：第一次请求前取一次，存起来。
    private func ensureBuvid() async {
        if buvidChecked || !(cookies["buvid3"] ?? "").isEmpty { buvidChecked = true; return }
        if let d = try? await request("https://api.bilibili.com/x/frontend/finger/spi").obj("data") {
            if let b3 = d.str("b_3") { cookies["buvid3"] = b3 }
            if let b4 = d.str("b_4") { cookies["buvid4"] = b4 }
            if cookies["b_nut"] == nil { cookies["b_nut"] = String(Int64(Date().timeIntervalSince1970)) }
            saveCookies()
        }
        buvidChecked = true
    }

    // MARK: WBI 签名

    private func wbiKey() async throws -> String {
        if let k = mixinKey, Date().timeIntervalSince(mixinAt) < 6 * 3600 { return k }
        let img = try await request("https://api.bilibili.com/x/web-interface/nav").obj("data")?.obj("wbi_img")
        func name(_ u: String?) -> String {
            let last = (u ?? "").split(separator: "/").last.map(String.init) ?? ""
            return last.substringBefore(".")
        }
        let raw = Array(name(img?.str("img_url")) + name(img?.str("sub_url")))
        guard raw.count >= 64 else { throw HTTPError.message("获取 B 站签名密钥失败") }
        let key = String(Self.mixin.map { raw[$0] }.prefix(32))
        mixinKey = key
        mixinAt = Date()
        return key
    }

    private static func md5(_ s: String) -> String {
        Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func signedQuery(_ params: [String: String]) async throws -> String {
        var p = params.mapValues { v in v.filter { !"!'()*".contains($0) } }
        p["wts"] = String(Int64(Date().timeIntervalSince1970))
        let q = Self.query(p.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        let key = try await wbiKey()
        return q + "&w_rid=" + Self.md5(q + key)
    }

    /// 统一 GET：code != 0 时抛出带中文说明的错误。
    private func get(_ base: String, _ params: [String: String] = [:], wbi: Bool = false) async throws -> JSON {
        await ensureBuvid()
        let q: String
        if wbi { q = try await signedQuery(params) } else { q = Self.query(params.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }) }
        let r = try await request(q.isEmpty ? base : base + "?" + q)
        let code = r.int("code")
        if code != 0 {
            switch code {
            case -101: throw HTTPError.message("需要登录 B 站账号")
            case -352, -412: throw HTTPError.message("B 站风控拦截，请稍后再试")
            case -404, 62002, 62004: throw HTTPError.message("视频不存在或已删除")
            case -403: throw HTTPError.message("没有权限访问（可能需要大会员）")
            default: throw HTTPError.message(r.str("message").map { "B 站：\($0)" } ?? "B 站返回错误 \(code)")
            }
        }
        return r
    }

    /// 启动后校验登录、刷新昵称头像。网络失败保留登录态；服务端明确说未登录才清掉。
    func verifyLogin() async {
        guard isLoggedIn, let nav = try? await request("https://api.bilibili.com/x/web-interface/nav") else { return }
        let d = nav.obj("data")
        if nav.int("code") == -101 || (d?.has("isLogin") == true && d?.bool("isLogin") == false) {
            logout()
            return
        }
        applyNav(d)
    }

    private func applyNav(_ d: JSON?) {
        guard let d, let name = d.str("uname") else { return }
        let face = Self.https(d.str("face") ?? "")
        defaults.set(name, forKey: "bili_nick")
        defaults.set(face, forKey: "bili_avatar")
        account = BiliAccount(mid: d.int64("mid"), nickname: name, avatarUrl: face.isEmpty ? nil : face, vip: d.int("vipStatus") == 1)
    }

    func createQr() async -> QrCode? {
        guard let d = try? await get("https://passport.bilibili.com/x/passport-login/web/qrcode/generate").obj("data"),
              let key = d.str("qrcode_key"), let url = d.str("url") else { return nil }
        return QrCode(key: key, content: url)
    }

    func pollQr(_ key: String) async -> QrPoll {
        let d: JSON?
        do { d = try await get("https://passport.bilibili.com/x/passport-login/web/qrcode/poll", ["qrcode_key": key]).obj("data") } catch {
            return QrPoll(state: .error, message: error.localizedDescription, transient: true)
        }
        switch d?.int("code", -1) ?? -1 {
        case 0:
            // Cookie 一般已经通过 Set-Cookie 拿到；保险起见再从跳转地址的参数里补一次
            if let u = d?.str("url"), let comps = URLComponents(string: u) {
                for k in ["SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5"] {
                    if let v = comps.queryItems?.first(where: { $0.name == k })?.value, !v.isEmpty { cookies[k] = v }
                }
            }
            saveCookies()
            guard isLoggedIn else { return QrPoll(state: .error, message: "登录失败，请重试") }
            if let nav = try? await request("https://api.bilibili.com/x/web-interface/nav") { applyNav(nav.obj("data")) }
            if account == nil { account = BiliAccount(mid: Int64(cookies["DedeUserID"] ?? "") ?? 0, nickname: "B 站用户", avatarUrl: nil, vip: false) }
            return QrPoll(state: .success)
        case 86101: return QrPoll(state: .waiting)
        case 86090: return QrPoll(state: .scanned)
        case 86038: return QrPoll(state: .expired)
        default: return QrPoll(state: .error, message: d?.str("message") ?? "")
        }
    }

    func logout() {
        for k in ["SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "sid"] { cookies.removeValue(forKey: k) }
        saveCookies()
        defaults.removeObject(forKey: "bili_nick")
        defaults.removeObject(forKey: "bili_avatar")
        account = nil
    }

    // MARK: 歌曲转换

    static func https(_ s: String) -> String {
        if s.hasPrefix("//") { return "https:" + s }
        if s.hasPrefix("http://") { return "https://" + s.dropFirst(7) }
        return s
    }

    /// 「4:12」「1:02:03」→ 毫秒。
    private static func parseLength(_ s: String?) -> Int64 {
        guard let s, !s.isBlank else { return 0 }
        return s.split(separator: ":").reduce(Int64(0)) { $0 * 60 + (Int64($1.trimmingCharacters(in: .whitespaces)) ?? 0) } * 1000
    }

    /// 视频（或其中一 P）→ 歌曲。id 为 BV 号，具体某一 P 时为「BV号_cid」。
    /// 歌名 / 歌手从标题里解析，认不出歌手时用 UP 主；artistId 是 UP 主 mid，cloudAlbumId 是 BV 号。
    private static func song(_ bvid: String, _ videoTitle: String, _ owner: String, _ ownerMid: Int64, _ cover: String?, _ durationMs: Int64,
                             cid: Int64? = nil, part: String? = nil, pageCount: Int = 1) -> Song {
        let parsed = BiliTitle.parse(videoTitle, uploader: owner)
        let title = (part != nil && pageCount > 1) ? BiliTitle.partTitle(part!, parsed.title) : parsed.title
        let c = cover.map(https)
        return Song(
            source: .bili,
            id: (cid ?? 0) > 0 ? "\(bvid)_\(cid!)" : bvid,
            title: title,
            artist: (parsed.artist?.isBlank == false) ? parsed.artist! : owner,
            album: pageCount > 1 ? parsed.title : owner,
            durationMs: durationMs,
            coverUrl: NetGuard.isBili(c) ? c : nil,
            artistId: ownerMid > 0 ? String(ownerMid) : nil,
            cloudAlbumId: bvid
        )
    }

    private static func isBv(_ s: String?) -> Bool { s.map { bvRx.matches($0) } ?? false }

    // MARK: 搜索 / 热门

    /// 搜索音乐区视频（tids=3 含全部音乐子分区）。
    func search(_ keyword: String, page: Int = 1) async throws -> [Song] {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        if kw.isEmpty { return [] }
        let r = try await get("https://api.bilibili.com/x/web-interface/wbi/search/type",
                              ["search_type": "video", "keyword": kw, "page": String(page), "tids": "3", "order": "totalrank"], wbi: true)
        return (r.obj("data")?.arr("result") ?? []).compactMap { o in
            guard let bvid = o.str("bvid"), Self.isBv(bvid) else { return nil }
            return Self.song(bvid, o.str("title") ?? "", BiliTitle.plain(o.str("author") ?? ""), o.int64("mid"), o.str("pic"), Self.parseLength(o.str("duration")))
        }
    }

    /// 搜索 UP 主（当“歌手”）。
    func searchUsers(_ keyword: String, limit: Int = 30) async throws -> [Artist] {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        if kw.isEmpty { return [] }
        let r = try await get("https://api.bilibili.com/x/web-interface/wbi/search/type",
                              ["search_type": "bili_user", "keyword": kw, "page": "1"], wbi: true)
        return (r.obj("data")?.arr("result") ?? []).prefix(limit).compactMap { o in
            let mid = o.int64("mid")
            guard mid > 0, let name = o.str("uname") else { return nil }
            return Artist(source: .bili, id: String(mid), name: BiliTitle.plain(name), picUrl: o.str("upic").map(Self.https),
                          songCount: o.int("videos"), brief: o.str("usign") ?? "")
        }
    }

    func hotSearches() async -> [String] {
        var r = URLRequest(url: URL(string: "https://s.search.bilibili.com/main/hotword")!)
        r.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        guard let res = try? await session.data(for: r), let o = JSONUtil.parse(res.0) else { return [] }
        return o.arr("list").compactMap { $0.str("keyword") ?? $0.str("show_name") }
    }

    /// 音乐区热门（排行榜，不用登录）。
    /// 1003 是改版后的音乐分区；旧的 3 还能请求，但内容停在 2025 年 4 月，不能用。新分区要带签名，否则会被风控。
    func musicHot() async throws -> [Song] {
        let r = try await get("https://api.bilibili.com/x/web-interface/ranking/v2", ["rid": "1003", "type": "all"], wbi: true)
        let list = r.obj("data")?.arr("list") ?? []
        if list.isEmpty { throw HTTPError.message("榜单加载失败") }
        return list.compactMap { o in
            guard let bvid = o.str("bvid"), Self.isBv(bvid) else { return nil }
            let owner = o.obj("owner")
            return Self.song(bvid, o.str("title") ?? "", owner?.str("name") ?? "", owner?.int64("mid") ?? 0, o.str("pic"), o.int64("duration") * 1000, cid: o.int64("cid"))
        }
    }

    /// 相关推荐（自动续播用），只留 1–15 分钟的视频。
    func related(_ id: String) async -> [Song] {
        let b = id.substringBefore("_")
        guard Self.isBv(b), let r = try? await get("https://api.bilibili.com/x/web-interface/archive/related", ["bvid": b]) else { return [] }
        return r.arr("data").compactMap { o in
            guard let bvid = o.str("bvid"), Self.isBv(bvid) else { return nil }
            let sec = o.int64("duration")
            guard (60...900).contains(sec) else { return nil }
            let owner = o.obj("owner")
            return Self.song(bvid, o.str("title") ?? "", owner?.str("name") ?? "", owner?.int64("mid") ?? 0, o.str("pic"), sec * 1000, cid: o.int64("cid"))
        }
    }

    // MARK: 视频（多 P）

    private struct View {
        var bvid, title, owner: String
        var ownerMid: Int64
        var cover: String?
        var desc: String
        var pubdate: Int64
        var pages: [JSON]

        func songs() -> [Song] {
            pages.map { p in
                BiliApi.song(bvid, title, owner, ownerMid, cover, p.int64("duration") * 1000, cid: p.int64("cid"), part: p.str("part"), pageCount: pages.count)
            }
        }
    }

    private func view(_ bvid: String) async throws -> View {
        let d = try await get("https://api.bilibili.com/x/web-interface/view", ["bvid": bvid]).obj("data")
        let pages = d?.arr("pages") ?? []
        if let cid = pages.first?.int64("cid"), cid > 0 { firstCid[bvid] = cid }
        let owner = d?.obj("owner")
        return View(bvid: bvid, title: d?.str("title") ?? "", owner: owner?.str("name") ?? "", ownerMid: owner?.int64("mid") ?? 0,
                    cover: d?.str("pic"), desc: d?.str("desc") ?? "", pubdate: d?.int64("pubdate") ?? 0, pages: pages)
    }

    /// 视频详情当“专辑”：每 P 一首。
    func albumPage(_ bvid: String) async throws -> AlbumPage {
        guard Self.isBv(bvid) else { throw HTTPError.message("视频 ID 无效") }
        let v = try await view(bvid)
        let songs = v.songs()
        var date = ""
        if v.pubdate > 0 {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            date = f.string(from: Date(timeIntervalSince1970: TimeInterval(v.pubdate)))
        }
        let album = Album(source: .bili, id: bvid, name: BiliTitle.parse(v.title, uploader: v.owner).title, artist: v.owner,
                          artistId: String(v.ownerMid), coverUrl: v.cover.map(Self.https), publishDate: date,
                          trackCount: songs.count, description: v.desc.trimmingCharacters(in: .whitespacesAndNewlines))
        return AlbumPage(album: album, songs: songs)
    }

    /// 列表里的多 P 视频展开成每 P 一首（最多展开 40 个视频，免得触发风控）。
    private func expandMultiPart(_ items: [(Song, Int)]) async -> [Song] {
        var out: [Song] = []
        var budget = 40
        for (s, pages) in items {
            if pages > 1 && budget > 0 {
                budget -= 1
                if let v = try? await view(s.id.substringBefore("_")) { out += v.songs(); continue }
            }
            out.append(s)
        }
        return out
    }

    // MARK: 收藏夹 / 稍后再看（当歌单）

    func userPlaylists() async throws -> [CloudPlaylist] {
        guard isLoggedIn else { return [] }
        guard let mid = cookies["DedeUserID"] ?? account.map({ String($0.mid) }) else { return [] }
        var out: [CloudPlaylist] = []
        if let toview = try? await get("https://api.bilibili.com/x/v2/history/toview").obj("data") {
            out.append(CloudPlaylist(source: .bili, id: Self.toview, name: "稍后再看", trackCount: toview.int("count"),
                                     coverUrl: toview.arr("list").first?.str("pic").map(Self.https)))
        }
        var pn = 1
        while pn <= 5 {
            let d = try await get("https://api.bilibili.com/x/v3/fav/folder/created/list", ["up_mid": mid, "pn": String(pn), "ps": "50"]).obj("data")
            for f in d?.arr("list") ?? [] {
                let cover = f.str("cover").map(Self.https)
                out.append(CloudPlaylist(source: .bili, id: Self.fav + String(f.int64("id")), name: f.str("title") ?? "收藏夹",
                                         trackCount: f.int("media_count"), coverUrl: NetGuard.isBili(cover) ? cover : nil, subtitle: "B 站收藏夹"))
            }
            if d?.bool("has_more") != true { break }
            pn += 1
        }
        return out
    }

    func playlistTracks(_ id: String) async throws -> [Song] {
        if id == Self.toview {
            let list = try await get("https://api.bilibili.com/x/v2/history/toview").obj("data")?.arr("list") ?? []
            return await expandMultiPart(list.compactMap { o in
                guard let bvid = o.str("bvid"), Self.isBv(bvid) else { return nil }
                let owner = o.obj("owner")
                return (Self.song(bvid, o.str("title") ?? "", owner?.str("name") ?? "", owner?.int64("mid") ?? 0, o.str("pic"), o.int64("duration") * 1000), max(1, o.int("videos", 1)))
            })
        }
        guard id.hasPrefix(Self.fav) else { return [] }
        let mediaId = String(id.dropFirst(Self.fav.count))
        var items: [(Song, Int)] = []
        var pn = 1
        while pn <= 50 {
            let d = try await get("https://api.bilibili.com/x/v3/fav/resource/list",
                                  ["media_id": mediaId, "pn": String(pn), "ps": "20", "platform": "web", "order": "mtime"]).obj("data")
            for m in d?.arr("medias") ?? [] {
                // type 2 = 视频；attr != 0 一般是已失效
                guard m.int("type") == 2, m.int("attr") == 0, let bvid = m.str("bvid"), Self.isBv(bvid) else { continue }
                let up = m.obj("upper")
                items.append((Self.song(bvid, m.str("title") ?? "", up?.str("name") ?? "", up?.int64("mid") ?? 0, m.str("cover"), m.int64("duration") * 1000), max(1, m.int("page", 1))))
            }
            if d?.bool("has_more") != true { break }
            pn += 1
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        return await expandMultiPart(items)
    }

    // MARK: UP 主（当歌手）

    func artistPage(_ mid: String) async throws -> ArtistPage {
        guard let m = Int64(mid), m > 0 else { throw HTTPError.message("UP 主 ID 无效") }
        let c = try? await get("https://api.bilibili.com/x/web-interface/card", ["mid": String(m)]).obj("data")
        let info = c?.obj("card")
        let upName = info?.str("name") ?? ""
        // 合集接口不返回 UP 主名：歌手 / 专辑为空的补上
        let list = await upVideos(m).map { s -> Song in
            var s = s
            if !upName.isEmpty {
                if s.artist.isBlank { s.artist = upName }
                if s.album.isBlank { s.album = upName }
            }
            return s
        }
        if info == nil && list.isEmpty { throw HTTPError.message("UP 主信息加载失败") }
        let fans = info?.int64("fans") ?? 0
        let fansText = fans > 0 ? (fans >= 10_000 ? "\(fans / 10_000)万 粉丝" : "\(fans) 粉丝") : nil
        let artist = Artist(source: .bili, id: String(m), name: info?.str("name") ?? list.first?.album ?? "UP 主",
                            picUrl: info?.str("face").map(Self.https), songCount: c?.int("archive_count") ?? 0,
                            brief: [fansText, info?.str("sign")].compactMap { $0 }.joined(separator: " · "))
        return ArtistPage(artist: artist, hotSongs: list, albums: [])
    }

    func artistTopSongs(_ mid: String) async -> [Song] {
        guard let m = Int64(mid) else { return [] }
        return await upVideos(m)
    }

    /// UP 主投稿：先用投稿接口（要 WBI，偶尔风控），失败退到不需要签名的合集接口。
    private func upVideos(_ mid: Int64) async -> [Song] {
        if let r = try? await get("https://api.bilibili.com/x/space/wbi/arc/search", [
            "mid": String(mid), "ps": "50", "pn": "1", "order": "pubdate", "platform": "web", "web_location": "1550101", "order_avoided": "true",
            "dm_img_inter": #"{"ds":[],"wh":[0,0,0],"of":[0,0,0]}"#, "dm_img_list": "[]",
            "dm_img_str": "V2ViR0wgMS4wIChPcGVuR0wgRVMgMi4wIENocm9taXVtKQ",
            "dm_cover_img_str": "QU5HTEUgKEdvb2dsZSwgVnVsa2FuIDEuMy4wIChTd2lmdFNoYWRlcikp",
        ], wbi: true) {
            let list: [Song] = (r.obj("data")?.obj("list")?.arr("vlist") ?? []).compactMap { o in
                guard let bvid = o.str("bvid"), Self.isBv(bvid) else { return nil }
                return Self.song(bvid, o.str("title") ?? "", o.str("author") ?? "", mid, o.str("pic"), Self.parseLength(o.str("length")))
            }
            if !list.isEmpty { return list }
        }
        guard let r = try? await get("https://api.bilibili.com/x/series/recArchivesByKeywords", ["mid": String(mid), "keywords": "", "ps": "50"]) else { return [] }
        return (r.obj("data")?.arr("archives") ?? []).compactMap { o in
            guard let bvid = o.str("bvid"), Self.isBv(bvid) else { return nil }
            return Self.song(bvid, o.str("title") ?? "", "", mid, o.str("pic"), o.int64("duration") * 1000)
        }
    }

    // MARK: 音源

    private static func goodUrl(_ u: String) -> Bool { u.hasPrefix("https://") && NetGuard.isBili(u) }

    /// 同一条音频流的主地址 + 备用地址里挑一个：优先正式 CDN，其次 PCDN（mcdn / 带端口）。
    private static func pickUrl(_ stream: JSON?) -> String? {
        guard let stream else { return nil }
        var all: [String] = []
        if let b = stream.str("baseUrl") ?? stream.str("base_url") { all.append(b) }
        let backups = stream.rawArr("backupUrl").isEmpty ? stream.rawArr("backup_url") : stream.rawArr("backupUrl")
        all += backups.compactMap { $0 as? String }.filter { !$0.isEmpty }
        all = all.filter(goodUrl)
        let port = Rx(#"://[^/]+:\d+"#)
        let cdn = all.filter { !$0.contains("mcdn") && !port.contains($0) }
        // akamaized 不收 bytes=0- 这种开口请求，有别的就不用它
        return cdn.first { !$0.contains("akamaized") } ?? cdn.first ?? all.first
    }

    /// 按首选音质取音频地址，取不到依次降级。
    func streamUrl(_ id: String, quality: String) async throws -> String {
        let bvid = id.substringBefore("_")
        guard Self.isBv(bvid) else { throw HTTPError.message("B 站视频号不对：\(id)") }
        var cid: Int64? = id.contains("_") ? Int64(id.split(separator: "_").last.map(String.init) ?? "") : nil
        if cid == nil { cid = firstCid[bvid] }
        if cid == nil { _ = try await view(bvid); cid = firstCid[bvid] }
        guard let cid else { throw HTTPError.message("这个视频没有分 P 信息") }
        guard let d = try await get("https://api.bilibili.com/x/player/wbi/playurl",
                                    ["bvid": bvid, "cid": String(cid), "fnval": "4048", "fnver": "0", "fourk": "1", "qn": "0"], wbi: true)
            .obj("data")?.obj("dash") else { throw HTTPError.message("这个视频没有可播放的音频") }
        let aac = d.arr("audio").sorted { $0.int("id") > $1.int("id") }
        let flac = d.obj("flac")?.obj("audio")
        let dolby = d.obj("dolby")?.arr("audio").first
        let start = levels.firstIndex(of: quality) ?? 0
        for lv in levels[start...] {
            let url: String?
            switch lv {
            case "dolby": url = Self.pickUrl(dolby)
            case "lossless": url = Self.pickUrl(flac)
            case "higher": url = Self.pickUrl(aac.first { $0.int("id") == 30280 }) ?? Self.pickUrl(aac.first)
            default: url = Self.pickUrl(aac.first { $0.int("id") == 30232 }) ?? Self.pickUrl(aac.last)
            }
            if let url { return url }
        }
        throw HTTPError.message("这个视频没有可用的音频流")
    }
}

extension String {
    func substringBefore(_ s: String) -> String {
        if let r = range(of: s) { return String(self[..<r.lowerBound]) }
        return self
    }
}
