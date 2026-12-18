import Foundation

/// 接口返回的 JSON 对象。字段经常缺失或类型不定（数字有时是字符串），统一用下面这些宽松的取值方法。
typealias JSON = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func obj(_ k: String) -> JSON? { self[k] as? JSON }

    func arr(_ k: String) -> [JSON] {
        (self[k] as? [Any])?.compactMap { $0 as? JSON } ?? []
    }

    func rawArr(_ k: String) -> [Any] { (self[k] as? [Any]) ?? [] }

    /// 非空字符串；数字也转成字符串。
    func str(_ k: String) -> String? {
        if let s = self[k] as? String { return s.isEmpty ? nil : s }
        if let n = self[k] as? NSNumber { return n.stringValue }
        return nil
    }

    func int(_ k: String, _ def: Int = 0) -> Int {
        if let n = self[k] as? NSNumber { return n.intValue }
        if let s = self[k] as? String, let v = Int(s) { return v }
        return def
    }

    func int64(_ k: String) -> Int64 {
        if let n = self[k] as? NSNumber { return n.int64Value }
        if let s = self[k] as? String, let v = Int64(s) { return v }
        return 0
    }

    func double(_ k: String) -> Double {
        if let n = self[k] as? NSNumber { return n.doubleValue }
        if let s = self[k] as? String, let v = Double(s) { return v }
        return 0
    }

    func bool(_ k: String) -> Bool {
        if let n = self[k] as? NSNumber { return n.boolValue }
        if let s = self[k] as? String { return s == "true" || s == "1" }
        return false
    }

    func has(_ k: String) -> Bool { self[k] != nil && !(self[k] is NSNull) }
}

enum JSONUtil {
    static func parse(_ data: Data) -> JSON? {
        (try? JSONSerialization.jsonObject(with: data)) as? JSON
    }

    static func parseArray(_ data: Data) -> [Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [Any]
    }

    static func string(_ obj: Any) -> String {
        guard JSONSerialization.isValidJSONObject(obj),
              let d = try? JSONSerialization.data(withJSONObject: obj) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }
}

extension String {
    /// 表单 / 查询参数编码：只保留 RFC 3986 的非保留字符。
    var formEncoded: String {
        // 只允许 ASCII（CharacterSet.alphanumerics 包含中文等字母，不能用）
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }

    func substringBefore(_ c: Character) -> String {
        if let i = firstIndex(of: c) { return String(self[..<i]) }
        return self
    }
}

enum HTTPError: LocalizedError {
    case status(Int)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .status(let c): return "网络错误（\(c)）"
        case .message(let m): return m
        }
    }
}
