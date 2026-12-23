import Foundation
import CryptoKit

/// 不自动跟随跳转：登录流程要从各步的 Set-Cookie / Location 里取值。
final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// 不带系统 Cookie 的会话（Cookie 全部手动管理）。
func manualCookieSession(timeout: TimeInterval = 20, followRedirects: Bool = true) -> URLSession {
    let c = URLSessionConfiguration.default
    c.httpShouldSetCookies = false
    c.httpCookieAcceptPolicy = .never
    c.httpCookieStorage = nil
    c.urlCache = nil
    c.timeoutIntervalForRequest = timeout
    return URLSession(configuration: c, delegate: followRedirects ? nil : NoRedirectDelegate(), delegateQueue: nil)
}

func setCookies(_ rsp: URLResponse, _ url: URL) -> [HTTPCookie] {
    guard let h = rsp as? HTTPURLResponse else { return [] }
    var fields: [String: String] = [:]
    for (k, v) in h.allHeaderFields { if let k = k as? String, let v = v as? String { fields[k] = v } }
    return HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
}

/// QQ 音乐请求层：统一接口（musicu.fcg）、zzc 签名、QQ / 微信扫码登录、凭证刷新。
/// 对应安卓版 QQMusicClient（请求格式参考 luren-dc/QQMusicApi，GPL-3.0）。
final class QQMusicClient: @unchecked Sendable {
    static let webUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    private static let musicu = "https://u.y.qq.com/cgi-bin/musicu.fcg"
    private static let wxAppId = "wx48db31d50e334801"

    private let session = manualCookieSession(timeout: 40, followRedirects: false)
    private let lock = NSLock()
    private var _credential: JSON?

    var credential: JSON? {
        get { lock.withLock { _credential } }
        set { lock.withLock { _credential = newValue } }
    }

    var musicId: Int64 { credential?.int64("musicid") ?? 0 }
    var musicKey: String { credential?.str("musickey") ?? "" }
    var loginType: Int {
        let t = credential?.int("loginType") ?? 0
        return t != 0 ? t : (musicKey.hasPrefix("W_X") ? 1 : 2)
    }
    var hasCredential: Bool { musicId > 0 && !musicKey.isEmpty }

    var keyExpiresAtMs: Int64? {
        let created = credential?.int64("musickeyCreateTime") ?? 0
        let expiresIn = credential?.int64("keyExpiresIn") ?? 0
        guard created > 0, expiresIn > 0 else { return nil }
        return (created + expiresIn) * 1000
    }

    private var authCookie: String { "uin=\(musicId); qqmusic_uin=\(musicId); qm_keyst=\(musicKey); qqmusic_key=\(musicKey)" }

    private func get(_ url: String, referer: String? = nil, cookie: String? = nil) async throws -> (Data, URLResponse) {
        var r = URLRequest(url: URL(string: url)!)
        r.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        if let referer { r.setValue(referer, forHTTPHeaderField: "Referer") }
        if let cookie, !cookie.isEmpty { r.setValue(cookie, forHTTPHeaderField: "Cookie") }
        return try await session.data(for: r)
    }

    // MARK: 统一接口

    private func comm(desktop: Bool, tmeLoginType: Int?) -> JSON {
        let gtk = musicKey.isEmpty ? 5381 : Self.hash33(musicKey, seed: 5381)
        var c: JSON
        if desktop {
            c = ["ct": "19", "cv": "2201", "chid": "0", "guid": Self.guid().uppercased(), "g_tk": String(gtk)]
        } else {
            c = ["ct": "24", "cv": "4747474", "platform": "yqq.json", "chid": "0", "g_tk": String(gtk), "g_tk_new_20200303": String(gtk),
                 "format": "json", "inCharset": "utf-8", "outCharset": "utf-8", "notice": "0", "need_new_code": "1"]
        }
        c["uin"] = String(musicId)
        if hasCredential {
            c["qq"] = String(musicId)
            c["authst"] = musicKey
            c["tmeLoginType"] = String(loginType)
        }
        if let tmeLoginType { c["tmeLoginType"] = String(tmeLoginType) }
        return c
    }

    /// 调用一个 模块.方法，返回 req_0（含 code 与 data）。
    func cgi(_ module: String, _ method: String, _ param: JSON, desktop: Bool = false, tmeLoginType: Int? = nil) async throws -> JSON? {
        let payload: JSON = ["comm": comm(desktop: desktop, tmeLoginType: tmeLoginType),
                             "req_0": ["module": module, "method": method, "param": param]]
        var r = URLRequest(url: URL(string: Self.musicu)!)
        r.httpMethod = "POST"
        r.httpBody = Data(JSONUtil.string(payload).utf8)
        r.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        r.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        r.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        if hasCredential { r.setValue(authCookie, forHTTPHeaderField: "Cookie") }
        let (data, _) = try await session.data(for: r)
        return JSONUtil.parse(data)?.obj("req_0")
    }

    // MARK: 扫码登录

    func createQqQr() async throws -> QrCode? {
        let url = "https://ssl.ptlogin2.qq.com/ptqrshow?appid=716027609&e=2&l=M&s=3&d=72&v=4&t=\(Double.random(in: 0..<1))&daid=383&pt_3rd_aid=100497308"
        let (data, rsp) = try await get(url, referer: "https://xui.ptlogin2.qq.com/")
        guard let qrsig = setCookies(rsp, URL(string: url)!).first(where: { $0.name == "qrsig" })?.value, !data.isEmpty else { return nil }
        return QrCode(key: "qq:" + qrsig, image: data)
    }

    func createWxQr() async throws -> QrCode? {
        let url = "https://open.weixin.qq.com/connect/qrconnect?appid=\(Self.wxAppId)" +
            "&redirect_uri=" + "https://y.qq.com/portal/wx_redirect.html?login_type=2&surl=https://y.qq.com/".formEncoded +
            "&response_type=code&scope=snsapi_login&state=STATE&href=" +
            "https://y.qq.com/mediastyle/music_v17/src/css/popup_wechat.css#wechat_redirect".formEncoded
        let (html, _) = try await get(url)
        let text = String(decoding: html, as: UTF8.self)
        guard let uuid = text.firstMatch(#"uuid=([A-Za-z0-9_\-]+)""#)?[1] else { return nil }
        let (img, _) = try await get("https://open.weixin.qq.com/connect/qrcode/\(uuid)", referer: "https://open.weixin.qq.com/connect/qrconnect")
        return img.isEmpty ? nil : QrCode(key: "wx:" + uuid, image: img)
    }

    enum QrStatus { case waiting, scanned, expired, refused, done, error }

    func pollQr(_ key: String) async throws -> (QrStatus, String) {
        if key.hasPrefix("qq:") { return try await pollQq(String(key.dropFirst(3))) }
        if key.hasPrefix("wx:") { return try await pollWx(String(key.dropFirst(3))) }
        return (.error, "unknown qr key")
    }

    private func pollQq(_ qrsig: String) async throws -> (QrStatus, String) {
        let url = "https://ssl.ptlogin2.qq.com/ptqrlogin?u1=" + "https://graph.qq.com/oauth2.0/login_jump".formEncoded +
            "&ptqrtoken=\(Self.hash33(qrsig))&ptredirect=0&h=1&t=1&g=1&from_ui=1&ptlang=2052&action=0-0-\(Int64(Date().timeIntervalSince1970 * 1000))" +
            "&js_ver=20102616&js_type=1&pt_uistyle=40&aid=716027609&daid=383&pt_3rd_aid=100497308&has_onekey=1"
        let (d, _) = try await get(url, referer: "https://xui.ptlogin2.qq.com/", cookie: "qrsig=\(qrsig)")
        let text = String(decoding: d, as: UTF8.self)
        guard let inner = text.firstMatch(#"ptuiCB\((.*?)\)"#)?[1] else { return (.error, "") }
        let parts = inner.allMatches(#"'((?:\\.|[^'])*)'"#).map { $0[1] }
        let msg = parts.count > 4 ? parts[4] : ""
        switch parts.first {
        case "66": return (.waiting, msg)
        case "67": return (.scanned, msg)
        case "65": return (.expired, msg)
        case "68": return (.refused, msg)
        case "0": break
        default: return (.error, msg)
        }
        let done = parts.count > 2 ? parts[2] : ""
        guard let sigx = done.firstMatch(#"(?:\?|&)ptsigx=(.+?)&s_url"#)?[1],
              let uin = done.firstMatch(#"(?:\?|&)uin=(.+?)&service"#)?[1] else { return (.error, "") }

        let checkUrl = "https://ssl.ptlogin2.graph.qq.com/check_sig?uin=\(uin)&pttype=1&service=ptqrlogin&nodirect=0&ptsigx=\(sigx)&s_url=" +
            "https://graph.qq.com/oauth2.0/login_jump".formEncoded +
            "&ptlang=2052&ptredirect=100&aid=716027609&daid=383&j_later=0&low_login_hour=0&regmaster=0&pt_login_type=3&pt_aid=0&pt_aaid=16&pt_light=0&pt_3rd_aid=100497308"
        let (_, rsp) = try await get(checkUrl, referer: "https://xui.ptlogin2.qq.com/")
        let cookies = setCookies(rsp, URL(string: checkUrl)!)
        guard let pskey = cookies.first(where: { $0.name == "p_skey" && !$0.value.isEmpty })?.value else { return (.error, "p_skey") }
        let all = cookies.filter { !$0.value.isEmpty }.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")

        let form: [(String, String)] = [
            ("response_type", "code"), ("client_id", "100497308"),
            ("redirect_uri", "https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/"),
            ("scope", "get_user_info,get_app_friends"), ("state", "state"), ("switch", ""),
            ("from_ptlogin", "1"), ("src", "1"), ("update_auth", "1"), ("openapi", "1010_1030"),
            ("g_tk", String(Self.hash33(pskey, seed: 5381))),
            ("auth_time", String(Int64(Date().timeIntervalSince1970) * 1000)),
            ("ui", UUID().uuidString.lowercased()),
        ]
        var req = URLRequest(url: URL(string: "https://graph.qq.com/oauth2.0/authorize")!)
        req.httpMethod = "POST"
        req.httpBody = Data(form.map { "\($0.0)=\($0.1.formEncoded)" }.joined(separator: "&").utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        req.setValue(all, forHTTPHeaderField: "Cookie")
        let (_, authRsp) = try await session.data(for: req)
        let location = (authRsp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location") ?? ""
        guard let code = location.firstMatch(#"code=(.+?)&"#)?[1], !code.isEmpty else { return (.error, "code") }

        let r = try await cgi("QQConnectLogin.LoginServer", "QQLogin", ["code": code], tmeLoginType: 2)
        return acceptLogin(r, 2)
    }

    private func pollWx(_ uuid: String) async throws -> (QrStatus, String) {
        // 长轮询：没有变化时服务端最多挂起约 25 秒
        guard let res = try? await get("https://lp.open.weixin.qq.com/connect/l/qrconnect?uuid=\(uuid)&_=\(Int64(Date().timeIntervalSince1970 * 1000))", referer: "https://open.weixin.qq.com/") else {
            return (.waiting, "")
        }
        let text = String(decoding: res.0, as: UTF8.self)
        guard let m = text.firstMatch(#"window\.wx_errcode=(\d+);window\.wx_code='([^']*)'"#) else { return (.error, "") }
        switch m[1] {
        case "408": return (.waiting, "")
        case "404": return (.scanned, "")
        case "402": return (.expired, "")
        case "403": return (.refused, "")
        case "405": break
        default: return (.error, m[1])
        }
        guard !m[2].isEmpty else { return (.error, "code") }
        let r = try await cgi("music.login.LoginServer", "Login", ["code": m[2], "strAppid": Self.wxAppId], tmeLoginType: 1)
        return acceptLogin(r, 1)
    }

    private func acceptLogin(_ r: JSON?, _ type: Int) -> (QrStatus, String) {
        let code = r?.int("code", -1) ?? -1
        guard code == 0, var data = r?.obj("data") else { return (.error, Self.loginErrorText(code)) }
        if !data.has("loginType") { data["loginType"] = type }
        guard data.int64("musicid") > 0, data.str("musickey") != nil else { return (.error, Self.loginErrorText(code)) }
        credential = data
        return (.done, "")
    }

    // MARK: 凭证刷新

    /// 用保存的 refresh_key 等字段换新的 musickey。true = 已刷新；false = 服务端拒绝。
    func refresh() async throws -> Bool {
        guard let c = credential, hasCredential else { return false }
        func s(_ k: String) -> String { c.str(k) ?? "" }
        var p: JSON = ["openid": s("openid"), "refresh_token": s("refresh_token"), "musickey": musicKey,
                       "unionid": s("unionid"), "refresh_key": s("refresh_key"), "loginMode": 2]
        if loginType == 1 {
            p["str_musicid"] = s("str_musicid").isEmpty ? String(musicId) : s("str_musicid")
        } else {
            p["access_token"] = s("access_token")
            p["expired_in"] = c.int64("expired_at")
            p["musicid"] = musicId
        }
        let r = try await cgi("music.login.LoginServer", "Login", p, tmeLoginType: loginType)
        guard r?.int("code", -1) == 0, var fresh = r?.obj("data"), fresh.str("musickey") != nil else { return false }
        for (k, v) in c where fresh[k] == nil { fresh[k] = v }
        if fresh["loginType"] == nil { fresh["loginType"] = loginType }
        credential = fresh
        return true
    }

    func nickname() async -> String? {
        guard hasCredential else { return nil }
        let url = "https://c6.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?format=json&inCharset=utf-8&outCharset=utf-8&notice=0" +
            "&cid=205360838&needNewCode=0&g_tk=\(Self.hash33(musicKey, seed: 5381))&loginUin=\(musicId)&hostUin=0&userid=\(musicId)&reqfrom=1"
        guard let res = try? await get(url, referer: "https://y.qq.com/", cookie: authCookie),
              let root = JSONUtil.parse(res.0), root.int("code", -1) == 0 else { return nil }
        let nick = root.obj("data")?.obj("creator")?.str("nick")
        return nick?.isBlank == false ? nick : nil
    }

    // MARK: 工具

    static func guid() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    static func hash33(_ s: String, seed: Int64 = 0) -> Int {
        var h = seed
        for u in s.unicodeScalars { h = ((h << 5) &+ h &+ Int64(u.value)) & 0xFFFFFFFFFFFF }
        return Int(h & 2147483647)
    }

    static func loginErrorText(_ code: Int) -> String {
        switch code {
        case 1000, 104400, 104401: return "登录已过期"
        case 20277, 20278, 20450: return "账号受限"
        case 20279: return "登录设备数已达上限"
        case 104604: return "请求过于频繁，请稍后再试"
        default: return "登录失败（\(code)）"
        }
    }
}

struct QQAccount: Hashable {
    var musicId: Int64
    var nickname: String
}

/// QQ 音乐业务层，对应安卓版 QQMusicApi：扫码登录、歌单、雷达推荐、搜索、歌手 / 专辑、音源、歌词。
actor QQMusicApi {
    private static let keyCred = "qq_credential"
    private let client = QQMusicClient()
    private let defaults = UserDefaults.standard
    private(set) var account: QQAccount?
    private var mediaMids: [String: String] = [:]

    private struct Level { var key, label, prefix, ext: String }
    private let levels = [
        Level(key: "lossless", label: "无损 FLAC", prefix: "F000", ext: "flac"),
        Level(key: "higher", label: "高品质 320k", prefix: "M800", ext: "mp3"),
        Level(key: "standard", label: "标准 128k", prefix: "M500", ext: "mp3"),
    ]
    nonisolated let qualities = [
        Quality(key: "standard", label: "标准 128k"),
        Quality(key: "higher", label: "高品质 320k"),
        Quality(key: "lossless", label: "无损 FLAC"),
    ]

    var isLoggedIn: Bool { client.hasCredential }

    init() {
        if let json = SecureStore.get(Self.keyCred), let obj = JSONUtil.parse(Data(json.utf8)) {
            client.credential = obj
            if client.hasCredential {
                account = QQAccount(musicId: client.musicId, nickname: UserDefaults.standard.string(forKey: "qq_nick") ?? "QQ 音乐用户")
            }
        }
    }

    private func saveSession() {
        if client.hasCredential, let c = client.credential {
            SecureStore.put(Self.keyCred, JSONUtil.string(c))
            let nick = defaults.string(forKey: "qq_nick") ?? ""
            account = QQAccount(musicId: client.musicId, nickname: nick.isEmpty ? "QQ 音乐用户" : nick)
        } else {
            SecureStore.put(Self.keyCred, nil)
            defaults.removeObject(forKey: "qq_nick")
            account = nil
        }
    }

    private nonisolated func cgi(_ m: String, _ f: String, _ p: JSON, desktop: Bool = false) async throws -> JSON? {
        try await client.cgi(m, f, p, desktop: desktop)
    }

    private func ok(_ r: JSON?) -> Bool { r?.int("code", -1) == 0 }

    /// 启动后校验：快到期就刷新凭证，顺便更新昵称。网络失败保留登录态。
    func verifyLogin() async {
        guard client.hasCredential else { return }
        let expires = client.keyExpiresAtMs
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if expires == nil || expires! - now < 12 * 3600_000 {
            if let refreshed = try? await client.refresh() {
                if !refreshed, let e = expires, e <= now { logout(); return }
            }
        }
        if let n = await client.nickname() { defaults.set(n, forKey: "qq_nick") }
        saveSession()
    }

    /// mode = "wx" / "qq"。
    func createQr(mode: String) async -> QrCode? {
        try? await (mode == "qq" ? client.createQqQr() : client.createWxQr())
    }

    func pollQr(_ key: String) async -> QrPoll {
        let status: QQMusicClient.QrStatus
        let msg: String
        do { (status, msg) = try await client.pollQr(key) } catch {
            return QrPoll(state: .error, message: error.localizedDescription, transient: true)
        }
        switch status {
        case .waiting: return QrPoll(state: .waiting, message: msg)
        case .scanned: return QrPoll(state: .scanned, message: msg)
        case .expired: return QrPoll(state: .expired, message: msg)
        case .refused: return QrPoll(state: .error, message: "已在手机上取消登录")
        case .done:
            if let n = await client.nickname() { defaults.set(n, forKey: "qq_nick") }
            saveSession()
            return QrPoll(state: .success)
        case .error: return QrPoll(state: .error, message: msg, transient: msg.isBlank)
        }
    }

    func logout() {
        client.credential = nil
        saveSession()
    }

    // MARK: 歌单 / 推荐 / 搜索

    func userPlaylists() async throws -> [CloudPlaylist] {
        guard isLoggedIn else { return [] }
        let r = try await cgi("music.musicasset.PlaylistBaseRead", "GetPlaylistByUin", ["uin": String(client.musicId)])
        guard ok(r) else { throw HTTPError.message("QQ 音乐歌单加载失败") }
        return (r?.obj("data")?.arr("v_playlist") ?? []).compactMap { p in
            let tid = p.int64("tid")
            guard tid != 0 else { return nil }
            let cover = ["picUrl", "bigpicUrl", "picurl", "logo"].compactMap { p.str($0) }.first.map(Self.https)
            return CloudPlaylist(source: .qq, id: String(tid), name: p.str("dirName") ?? "未命名歌单", trackCount: p.int("songNum"),
                                 coverUrl: NetGuard.isQQ(cover) ? cover : nil, isLiked: p.int("dirId") == 201)
        }
    }

    func playlistTracks(_ playlistId: String) async throws -> [Song] {
        guard let tid = Int64(playlistId) else { return [] }
        var songs: [JSON] = []
        let max = 5000
        while songs.count < max {
            let r = try await cgi("music.srfDissInfo.DissInfo", "CgiGetDiss", [
                "disstid": tid, "dirid": 0, "tag": 0, "song_begin": songs.count, "song_num": 1000,
                "userinfo": 0, "orderlist": 1, "onlysonglist": 1,
            ])
            guard ok(r) else {
                if songs.isEmpty { throw HTTPError.message("歌单加载失败") }
                break
            }
            let batch = r?.obj("data")?.arr("songlist") ?? []
            if batch.isEmpty { break }
            songs += batch
            if songs.count >= (r?.obj("data")?.int("total_song_num") ?? 0) { break }
        }
        return parseSongs(songs)
    }

    func radarRecommend() async throws -> [Song] {
        let r = try await cgi("music.recommend.TrackRelationServer", "GetRadarSong", ["Page": 1, "ReqType": 0, "FavSongs": [Any](), "EntranceSongs": [Any]()])
        guard ok(r) else { throw HTTPError.message("雷达推荐加载失败") }
        return parseSongs((r?.obj("data")?.arr("VecSongs") ?? []).compactMap { $0.obj("Track") })
    }

    /// search_type：0 单曲、1 歌手、2 专辑、3 歌单。偶发 2001 时退避重试。
    private func searchBody(_ keyword: String, _ type: Int, _ limit: Int) async throws -> JSON? {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        if kw.isEmpty { return nil }
        for attempt in 0..<4 {
            let r = try await cgi("music.search.SearchCgiService", "DoSearchForQQMusicDesktop", [
                "num_per_page": min(60, max(1, limit)), "page_num": 1, "query": kw, "search_type": type,
                "searchid": String(Int64.random(in: 1..<Int64.max)), "grp": 1,
            ], desktop: true)
            if ok(r) { return r?.obj("data")?.obj("body") }
            try await Task.sleep(nanoseconds: UInt64(500_000_000 * (attempt + 1)))
        }
        throw HTTPError.message("搜索太频繁，请稍后再试")
    }

    func search(_ keyword: String, limit: Int = 50) async throws -> [Song] {
        parseSongs(try await searchBody(keyword, 0, limit)?.obj("song")?.arr("list") ?? [])
    }

    func searchArtists(_ keyword: String, limit: Int = 30) async throws -> [Artist] {
        (try await searchBody(keyword, 1, limit)?.obj("singer")?.arr("list") ?? []).compactMap { o in
            guard let mid = o.str("singerMID"), Self.isMid(mid), let name = o.str("singerName") else { return nil }
            return Artist(source: .qq, id: mid, name: name, picUrl: Self.singerPic(mid, 300), songCount: o.int("songNum"), albumCount: o.int("albumNum"))
        }
    }

    func searchAlbums(_ keyword: String, limit: Int = 30) async throws -> [Album] {
        (try await searchBody(keyword, 2, limit)?.obj("album")?.arr("list") ?? []).compactMap { o in
            guard let mid = o.str("albumMID"), Self.isMid(mid), let name = o.str("albumName") else { return nil }
            return Album(source: .qq, id: mid, name: name, artist: o.str("singerName") ?? "", artistId: o.str("singerMID"),
                         coverUrl: Self.albumPic(mid, 300), publishDate: o.str("publicTime") ?? "", trackCount: o.int("song_count"))
        }
    }

    func searchPlaylists(_ keyword: String, limit: Int = 30) async throws -> [CloudPlaylist] {
        (try await searchBody(keyword, 3, limit)?.obj("songlist")?.arr("list") ?? []).compactMap { o in
            guard let id = o.str("dissid"), let name = o.str("dissname") else { return nil }
            let n = o.int64("listennum")
            let cover = o.str("imgurl").map(Self.https)
            return CloudPlaylist(source: .qq, id: id, name: name, trackCount: o.int("song_count"),
                                 coverUrl: NetGuard.isQQ(cover) ? cover : nil,
                                 subtitle: [o.obj("creator")?.str("name"), n >= 10_000 ? "\(n / 10_000)万次播放" : nil].compactMap { $0 }.joined(separator: " · "))
        }
    }

    func hotSearches() async -> [String] {
        guard let r = try? await cgi("music.musicsearch.HotkeyService", "GetHotkeyForQQMusicMobile",
                                     ["searchid": String(Int.random(in: 1..<99_999_999)), "remoteplace": "txt.miniapp.wxada7aab80ba27074"]), ok(r) else { return [] }
        return (r.obj("data")?.arr("vec_hotkey") ?? []).compactMap { $0.str("title") }
    }

    private func parseSongs(_ songs: [JSON]) -> [Song] {
        songs.compactMap { s in
            guard let mid = s.str("mid"), Self.isMid(mid) else { return nil }
            let mediaMid = s.obj("file")?.str("media_mid").flatMap { Self.isMid($0) ? $0 : nil }
            if let mediaMid { mediaMids[mid] = mediaMid }
            let singers = s.arr("singer")
            let albumMid = s.obj("album")?.str("mid") ?? ""
            let singerMid = singers.first?.str("mid") ?? ""
            // 现场版、翻唱等常常没有专辑，这时用歌手照片当封面
            let cover = Self.isMid(albumMid) ? Self.albumPic(albumMid, 500) : (Self.isMid(singerMid) ? Self.singerPic(singerMid, 500) : nil)
            return Song(
                source: .qq, id: mid, title: s.str("name") ?? s.str("title") ?? "未知曲目",
                artist: singers.compactMap { $0.str("name") }.joined(separator: " / "),
                album: s.obj("album")?.str("name") ?? s.obj("album")?.str("title") ?? "",
                durationMs: Int64(s.int("interval")) * 1000, coverUrl: cover, mediaMid: mediaMid,
                artistId: Self.isMid(singerMid) ? singerMid : nil, cloudAlbumId: Self.isMid(albumMid) ? albumMid : nil,
                vip: s.obj("pay")?.int("pay_play") == 1
            )
        }
    }

    // MARK: 歌手 / 专辑

    func artistPage(_ mid: String) async throws -> ArtistPage {
        guard Self.isMid(mid) else { throw HTTPError.message("歌手 ID 无效") }
        async let s = try? cgi("musichall.song_list_server", "GetSingerSongList", ["singerMid": mid, "order": 1, "begin": 0, "num": 50])
        async let a = try? cgi("music.musichallAlbum.AlbumListServer", "GetAlbumList", ["singerMid": mid, "order": 0, "begin": 0, "num": 60, "songNumTag": 0, "singerID": 0])
        async let i = try? cgi("music.musichallSinger.SingerInfoInter", "GetSingerDetail", ["singer_mids": [mid], "ex_singer": 1, "wiki_singer": 1, "group_singer": 0, "pic": 1, "photos": 0])
        let sr = (await s) ?? nil
        let ar = (await a) ?? nil
        let info = ((await i) ?? nil)?.obj("data")?.arr("singer_list").first
        if !ok(sr) && !ok(ar) { throw HTTPError.message("歌手信息加载失败") }
        let wiki = info?.str("wiki") ?? ""
        let desc = wiki.firstMatch(#"<desc><!\[CDATA\[([\s\S]*?)\]\]></desc>"#)?[1].trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let albums: [Album] = (ar?.obj("data")?.arr("albumList") ?? []).compactMap { o in
            guard let am = o.str("albumMid"), Self.isMid(am), let name = o.str("albumName") else { return nil }
            return Album(source: .qq, id: am, name: name, artist: o.str("singerName") ?? "", artistId: mid,
                         coverUrl: Self.albumPic(am, 300), publishDate: o.str("publishDate") ?? "", trackCount: o.int("totalNum"))
        }
        let artist = Artist(source: .qq, id: mid, name: info?.obj("basic_info")?.str("name") ?? "未知歌手", picUrl: Self.singerPic(mid, 500),
                            songCount: sr?.obj("data")?.int("totalNum") ?? 0, albumCount: ar?.obj("data")?.int("total") ?? 0, brief: desc)
        return ArtistPage(artist: artist, hotSongs: parseSongs((sr?.obj("data")?.arr("songList") ?? []).compactMap { $0.obj("songInfo") }), albums: albums)
    }

    func artistTopSongs(_ mid: String) async -> [Song] {
        guard Self.isMid(mid), let r = try? await cgi("musichall.song_list_server", "GetSingerSongList", ["singerMid": mid, "order": 1, "begin": 0, "num": 30]), ok(r) else { return [] }
        return parseSongs((r.obj("data")?.arr("songList") ?? []).compactMap { $0.obj("songInfo") })
    }

    func albumPage(_ mid: String) async throws -> AlbumPage {
        guard Self.isMid(mid) else { throw HTTPError.message("专辑 ID 无效") }
        async let info = try? cgi("music.musichallAlbum.AlbumInfoServer", "GetAlbumDetail", ["albumMid": mid])
        async let list = try? cgi("music.musichallAlbum.AlbumSongList", "GetAlbumSongList", ["albumMid": mid, "begin": 0, "num": 100, "order": 2])
        let d = ((await info) ?? nil)?.obj("data")
        let l = (await list) ?? nil
        guard ok(l) else { throw HTTPError.message("专辑加载失败") }
        let songs = parseSongs((l?.obj("data")?.arr("songList") ?? []).compactMap { $0.obj("songInfo") })
        let basic = d?.obj("basicInfo")
        let singer = d?.obj("singer")?.arr("singerList").first
        let total = l?.obj("data")?.int("totalNum") ?? 0
        let album = Album(source: .qq, id: mid, name: basic?.str("albumName") ?? songs.first?.album ?? "未知专辑",
                          artist: singer?.str("name") ?? songs.first?.artist ?? "", artistId: singer?.str("mid"),
                          coverUrl: Self.albumPic(mid, 500), publishDate: basic?.str("publishDate") ?? "",
                          trackCount: total > 0 ? total : songs.count,
                          description: (basic?.str("desc") ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        return AlbumPage(album: album, songs: songs)
    }

    // MARK: 歌词

    func lyrics(_ mid: String) async throws -> LyricBundle {
        guard Self.isMid(mid) else { return .empty }
        let r = try await cgi("music.musichallSong.PlayLyricInfo", "GetPlayLyricInfo", [
            "songMid": mid, "crypt": 0, "lrc_t": 0, "qrc": 0, "qrc_t": 0, "roma": 1, "roma_t": 0, "trans": 1, "trans_t": 0, "type": 0,
        ])
        guard ok(r), let d = r?.obj("data") else { return .empty }
        func dec(_ s: String?) -> String {
            guard let s, let data = Data(base64Encoded: s, options: .ignoreUnknownCharacters) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
        return LyricBundle(lrc: dec(d.str("lyric")), trans: dec(d.str("trans")), roma: dec(d.str("roma")))
    }

    // MARK: 音源

    private func mediaMid(_ mid: String) async -> String {
        if let m = mediaMids[mid] { return m }
        if let r = try? await cgi("music.trackInfo.UniformRuleCtrl", "CgiGetTrackInfo", ["ctx": 0, "client": 1, "types": [0], "modify_stamp": [0], "mids": [mid]]),
           let m = r.obj("data")?.arr("tracks").first?.obj("file")?.str("media_mid"), Self.isMid(m) {
            mediaMids[mid] = m
            return m
        }
        return mid
    }

    /// 按首选音质取地址，取不到依次降级。只接受腾讯域名下的地址。
    func streamUrl(_ mid: String, quality: String, knownMediaMid: String?) async -> String? {
        guard Self.isMid(mid) else { return nil }
        if let k = knownMediaMid, Self.isMid(k) { mediaMids[mid] = k }
        let media = await mediaMid(mid)
        let start = levels.firstIndex { $0.key == quality } ?? 0
        for q in levels[start...] {
            guard let r = try? await cgi("music.vkey.GetVkey", "UrlGetVkey", [
                "uin": String(client.musicId), "filename": ["\(q.prefix)\(media).\(q.ext)"], "guid": QQMusicClient.guid(),
                "songmid": [mid], "songtype": [0], "ctx": 0,
            ]), ok(r), let purl = r.obj("data")?.arr("midurlinfo").first?.str("purl") else { continue }
            let sip = (r.obj("data")?.rawArr("sip") ?? []).compactMap { $0 as? String }.first { $0.hasPrefix("https://") && NetGuard.isQQ($0) }
            let url = (sip ?? "https://isure.stream.qqmusic.qq.com/") + purl
            if NetGuard.isQQ(url) { return url }
        }
        return nil
    }

    // MARK: 工具

    static func isMid(_ s: String) -> Bool { s.range(of: "^[0-9A-Za-z]{6,32}$", options: .regularExpression) != nil }
    static func singerPic(_ mid: String, _ size: Int) -> String { "https://y.gtimg.cn/music/photo_new/T001R\(size)x\(size)M000\(mid).jpg" }
    static func albumPic(_ mid: String, _ size: Int) -> String { "https://y.gtimg.cn/music/photo_new/T002R\(size)x\(size)M000\(mid).jpg" }
    static func https(_ s: String) -> String { s.hasPrefix("http://") ? "https://" + s.dropFirst(7) : s }
}

extension String {
    /// 第一个匹配的各分组（0 = 整体）。
    func firstMatch(_ pattern: String) -> [String]? {
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = self as NSString
        guard let m = rx.firstMatch(in: self, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }

    func allMatches(_ pattern: String) -> [[String]] {
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = self as NSString
        return rx.matches(in: self, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }
}
