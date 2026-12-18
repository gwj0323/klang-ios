import Foundation
import CommonCrypto

/// 网易云 WeAPI 加密（与 Windows / 安卓版相同，源自 pyncm，Apache-2.0）。
/// 参数两次 AES-CBC 加密，第二次的密钥用固定的 RSA 密文 encSecKey 传递。
enum NeteaseCrypto {
    private static let aesKey = "0CoJUm6Qyw8W8jud"
    private static let aesIV = "0102030405060708"
    private static let secondKey = "mos9527ItoooItop"
    private static let encSecKey =
        "01a1c399271006da676da55763419f10f0e589515c49530b33418eec82202fc42dae0cd3aa4a2b7bdc3dafa7c6a918e405f3cdbc5d0349ef86913fc2dbe8764ed782e202e7828b547e85f6ae28b8b120bcf5fd3777a55731521612dcaff9813246a42876303b0f2307c9f264671ddc87159ff162e689fdfae5acb3af10250754"

    static func aesCbcBase64(_ plain: String, key: String) -> String {
        let data = Data(plain.utf8)
        let keyData = Data(key.utf8)
        let iv = Data(aesIV.utf8)
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var moved = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { inPtr in
                keyData.withUnsafeBytes { keyPtr in
                    iv.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, keyData.count, ivPtr.baseAddress,
                            inPtr.baseAddress, data.count,
                            outPtr.baseAddress, outCapacity, &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return "" }
        return out.prefix(moved).base64EncodedString()
    }

    static func weapi(_ json: String) -> [String: String] {
        ["params": aesCbcBase64(aesCbcBase64(json, key: aesKey), key: secondKey), "encSecKey": encSecKey]
    }
}

/// 带 Cookie 的网易云 HTTP 客户端（手动管理 Cookie，便于加密持久化）。
final class NeteaseClient: @unchecked Sendable {
    static let host = "https://music.163.com"
    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    private let lock = NSLock()
    private var cookies: [String: String] = [:]
    /// 服务端轮换了登录相关 Cookie 时回调（由业务层保存）。
    var onCookiesChanged: (@Sendable () -> Void)?

    let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.httpCookieStorage = nil
        c.timeoutIntervalForRequest = 15
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    init() { resetCookies() }

    var csrfToken: String { lock.withLock { cookies["__csrf"] ?? "" } }
    var hasMusicU: Bool { lock.withLock { cookies["MUSIC_U"] != nil } }

    /// 清空并恢复为未登录的 PC 客户端标识。
    func resetCookies() {
        lock.withLock {
            cookies = ["os": "pc", "appver": "3.0.18.203152", "channel": "netease"]
        }
    }

    func setCookies(_ map: [String: String]) { lock.withLock { cookies.merge(map) { _, new in new } } }
    func getCookies() -> [String: String] { lock.withLock { cookies } }

    private func cookieHeader() -> String {
        lock.withLock { cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; ") }
    }

    private func absorbSetCookie(_ rsp: HTTPURLResponse, url: URL) {
        var fields: [String: String] = [:]
        for (k, v) in rsp.allHeaderFields {
            if let k = k as? String, let v = v as? String { fields[k] = v }
        }
        let list = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        guard !list.isEmpty else { return }
        var changed = false
        lock.withLock {
            for c in list {
                if c.value.isEmpty || c.value == "deleted" {
                    // 某些接口会顺手下发删除 MUSIC_U 的头，不能因此丢掉登录态
                    if c.name == "MUSIC_U" { continue }
                    if cookies.removeValue(forKey: c.name) != nil { changed = true }
                } else if cookies[c.name] != c.value {
                    cookies[c.name] = c.value
                    if ["MUSIC_U", "__csrf", "MUSIC_R_T", "MUSIC_A_T"].contains(c.name) { changed = true }
                }
            }
        }
        if changed && hasMusicU { onCookiesChanged?() }
    }

    /// 调用 weapi 接口；网络错误抛出，返回体不是 JSON 时返回 nil。
    func weapi(_ path: String, _ payload: JSON = [:]) async throws -> JSON? {
        let csrf = csrfToken
        var p = payload
        p["csrf_token"] = csrf
        let form = NeteaseCrypto.weapi(JSONUtil.string(p))
        let body = form.map { "\($0.key)=\($0.value.formEncoded)" }.joined(separator: "&")
        let url = URL(string: "\(Self.host)\(path)?csrf_token=\(csrf.formEncoded)")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = Data(body.utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(Self.host, forHTTPHeaderField: "Referer")
        req.setValue(cookieHeader(), forHTTPHeaderField: "Cookie")
        let (data, rsp) = try await session.data(for: req)
        if let h = rsp as? HTTPURLResponse { absorbSetCookie(h, url: url) }
        return JSONUtil.parse(data)
    }

    /// 解析 Cookie 字符串（支持粘贴整段 Cookie 或 Set-Cookie，忽略 Path / Expires 等属性）。
    static func parseCookieString(_ raw: String) -> [String: String] {
        let ignored: Set<String> = ["path", "domain", "expires", "max-age", "secure", "httponly", "samesite"]
        var out: [String: String] = [:]
        guard let rx = try? NSRegularExpression(pattern: #"([A-Za-z0-9_\-.]+)=([^;,\s][^;\r\n]*?)(?:;|,|$)"#, options: [.anchorsMatchLines]) else { return out }
        let ns = raw as NSString
        for m in rx.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            let k = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let v = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
            if !k.isEmpty && !ignored.contains(k.lowercased()) { out[k] = v }
        }
        return out
    }
}
