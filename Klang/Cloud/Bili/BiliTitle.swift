import Foundation

/// 预编译的正则，带常用操作。
struct Rx {
    let re: NSRegularExpression

    init(_ pattern: String, ignoreCase: Bool = false, dotAll: Bool = false) {
        var o: NSRegularExpression.Options = []
        if ignoreCase { o.insert(.caseInsensitive) }
        if dotAll { o.insert(.dotMatchesLineSeparators) }
        re = try! NSRegularExpression(pattern: pattern, options: o)
    }

    struct Match {
        var groups: [String]
        /// 整体匹配在原串中的 UTF-16 范围
        var range: NSRange
    }

    private func make(_ m: NSTextCheckingResult, _ ns: NSString) -> Match {
        Match(groups: (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }, range: m.range)
    }

    func first(_ s: String) -> Match? {
        let ns = s as NSString
        return re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)).map { make($0, ns) }
    }

    func all(_ s: String) -> [Match] {
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { make($0, ns) }
    }

    func contains(_ s: String) -> Bool { first(s) != nil }

    /// 整串匹配。
    func matches(_ s: String) -> Bool {
        guard let m = first(s) else { return false }
        return m.range.location == 0 && m.range.length == (s as NSString).length
    }

    func replace(_ s: String, _ f: (Match) -> String) -> String {
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += f(make(m, ns))
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    func replace(_ s: String, with t: String) -> String { replace(s) { _ in t } }

    func split(_ s: String, limit: Int = 0) -> [String] {
        let ns = s as NSString
        var out: [String] = []
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            if limit > 0 && out.count == limit - 1 { break }
            out.append(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            last = m.range.location + m.range.length
        }
        out.append(ns.substring(from: last))
        return out
    }
}

extension String {
    func trimChars(_ chars: String) -> String { trimmingCharacters(in: CharacterSet(charactersIn: chars)) }

    /// UTF-16 偏移之前的部分。
    func prefixUTF16(_ n: Int) -> String { (self as NSString).substring(to: n) }
    func suffixUTF16(from n: Int) -> String { (self as NSString).substring(from: n) }
}

/// B 站视频标题 → 歌名 / 歌手。对应安卓版 BiliTitle。视频标题常见写法：
/// 「【中字】周杰伦《晴天》4K 现场」「周杰伦 - 晴天」「【周杰伦】晴天（Live）」「YOASOBI「KILLA」Official Music Video」……
/// 规则尽量保守：认不出来时宁可保留原标题（去掉明显的修饰词），歌手退回 UP 主名。
enum BiliTitle {
    struct Parsed { var title: String; var artist: String? }

    private static let noise = [
        "中字", "中文字幕", "中日字幕", "中英字幕", "双语", "字幕", "特效字幕", "官方", "官方MV", "MV", "PV", "Official", "official",
        "4K", "8K", "2K", "1080P", "1080p", "720P", "60帧", "60FPS", "120帧", "HiRes", "Hi-Res", "HIRES", "无损", "无损音质", "高音质", "高清", "超清", "蓝光",
        "完整版", "纯享版", "纯享", "Live", "LIVE", "live", "现场", "现场版", "Cover", "cover", "COVER", "翻唱", "伴奏", "歌词", "动态歌词", "附歌词", "歌词版",
        "循环", "单曲循环", "杜比", "Dolby", "杜比全景声", "首发", "音频", "音乐", "推荐", "神曲", "热门", "重制", "修复", "AI修复",
        "THE FIRST TAKE", "FIRST TAKE", "lyrics", "lyric",
    ]
    private static let noiseLower = noise.map { $0.lowercased() }
    private static let noiseSet = Set(noiseLower)

    private static let phraseNoise = Rx(#"\b(official\s+)?(music\s+video|lyric\s+video|lyrics\s+video|audio|visualizer|mv)\b"#, ignoreCase: true)
    private static let bracket = Rx(#"[【\[(（「『]([^】\])）」』]*)[】\])）」』]"#)
    private static let resolution = Rx(#"^\d{3,4}[pP]$"#)
    private static let cjk = Rx(#"[぀-ヿ一-鿿]"#)
    private static let trailingRomaji = Rx(#"\s*[(（][A-Za-z][A-Za-z\s'’.,!?-]*[)）]\s*$"#)
    private static let tags = Rx("<[^>]+>")
    private static let ws = Rx(#"\s+"#)
    private static let originalSinger = Rx(#"[(（\[【]\s*原唱\s*[:：]?\s*([^)）\]】]{1,30})[)）\]】]"#)

    /// 英文修饰词按整词匹配（免得「Oliver」里的 live 被误判），中文按包含。
    private static let noiseMatchers: [(String) -> Bool] = Array(Set(noiseLower)).map { n in
        if n.unicodeScalars.allSatisfy({ $0.value < 128 }) {
            let rx = Rx("(?<![a-z0-9])" + NSRegularExpression.escapedPattern(for: n) + "(?![a-z0-9])")
            return { rx.contains($0) }
        }
        return { $0.contains(n) }
    }

    static func unescape(_ s: String) -> String {
        var t = Rx("&#x([0-9a-fA-F]{1,6});").replace(s) { m in
            UInt32(m.groups[1], radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? m.groups[0]
        }
        t = Rx("&#(\\d{1,7});").replace(t) { m in
            UInt32(m.groups[1]).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? m.groups[0]
        }
        return t.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
    }

    static func plain(_ s: String) -> String { unescape(tags.replace(s, with: "")).trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func isNoise(_ inner: String) -> Bool {
        let l = inner.lowercased().trimmingCharacters(in: .whitespaces)
        if l.isEmpty { return true }
        if resolution.matches(l) { return true }
        if l.contains("原唱") { return true }
        return noiseMatchers.contains { $0(l) }
    }

    private static func cleanNoise(_ s: String) -> String {
        var t = bracket.replace(s) { m in isNoise(m.groups[1]) ? " " : m.groups[0] }
        t = phraseNoise.replace(t, with: " ")
        t = ws.split(t).filter { tok in !(!tok.isEmpty && (noiseSet.contains(tok.lowercased()) || resolution.matches(tok))) }.joined(separator: " ")
        return t.trimmingCharacters(in: .whitespaces).trimChars("-|｜/· @")
    }

    private static func tidyTitle(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if cjk.contains(t) {
            let stripped = trailingRomaji.replace(t, with: "")
            if !stripped.isBlank { return stripped.trimmingCharacters(in: .whitespaces) }
        }
        return t
    }

    private static func leadingName(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if let m = bracket.first(t), m.range.location == 0 {
            let inner = m.groups[1].trimmingCharacters(in: .whitespaces)
            return (!inner.isEmpty && inner.count <= 30 && !isNoise(inner)) ? inner : nil
        }
        let name = Rx(#"[\s【\[(（「『《]"#).split(t).first?.trimChars("-|｜:：·")
        guard let name, (1...30).contains(name.count) else { return nil }
        return name
    }

    private static func artistFrom(_ before: String) -> String? {
        let t = cleanNoise(before).trimChars("【】[] -|｜:：")
        return t.isEmpty ? nil : leadingName(t)
    }

    private static func ifBlank(_ s: String, _ f: String) -> String { s.isBlank ? f : s }

    static func parse(_ raw: String, uploader: String) -> Parsed {
        let full = plain(raw)
        // 1) 书名号最可靠
        if let m = Rx("《([^》]+)》").first(full) {
            let name = ifBlank(cleanNoise(m.groups[1]), m.groups[1].trimmingCharacters(in: .whitespaces))
            return Parsed(title: tidyTitle(name), artist: artistFrom(full.prefixUTF16(m.range.location)))
        }
        // 2) 日文引号「歌名」/『歌名』，前面要有歌手名
        if let m = Rx("[「『]([^」』]+)[」』]").all(full).first(where: { !isNoise($0.groups[1]) }) {
            if let artist = artistFrom(full.prefixUTF16(m.range.location)) {
                return Parsed(title: tidyTitle(ifBlank(cleanNoise(m.groups[1]), m.groups[1].trimmingCharacters(in: .whitespaces))), artist: artist)
            }
        }
        var t = cleanNoise(full)
        // 3) 开头的【…】：后面很短时是歌手；后面是一长串说明时更可能是歌名
        var bracketArtist: String?
        if let m = Rx(#"^[【\[]([^】\]]{1,24})[】\]]"#).first(t) {
            let inner = m.groups[1].trimmingCharacters(in: .whitespaces)
            let rest = t.suffixUTF16(from: m.range.location + m.range.length).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty { return Parsed(title: tidyTitle(inner), artist: nil) }
            if rest.count > 20 && !Rx(#"\s+[-–—]\s+|[|｜]"#).contains(rest) {
                return Parsed(title: tidyTitle(inner), artist: leadingName(rest))
            }
            bracketArtist = inner
            t = rest
        }
        // 4) 「歌手 - 歌名」
        let parts = Rx(#"\s+[-–—]\s+|\s*[|｜]\s*"#).split(t).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.count >= 2 {
            let a = parts[0], b = parts[1]
            if b.caseInsensitiveCompare(uploader) == .orderedSame { return Parsed(title: tidyTitle(a), artist: b) }
            if b.count > 20 && a.count <= 20 { return Parsed(title: tidyTitle(a), artist: bracketArtist ?? leadingName(b)) }
            if a.count <= 30 { return Parsed(title: tidyTitle(b), artist: a) }
            return Parsed(title: tidyTitle(a), artist: bracketArtist)
        }
        // 5) 「YOASOBI 夜に駆ける」：第一个词出现在 UP 主名里，就当歌手
        if bracketArtist == nil {
            let tokens = ws.split(t, limit: 2)
            if tokens.count == 2 && tokens[0].count >= 2 && uploader.range(of: tokens[0], options: .caseInsensitive) != nil {
                return Parsed(title: tidyTitle(tokens[1]), artist: tokens[0])
            }
        }
        // 翻唱视频：标了原唱就用原唱当歌手
        let original = originalSinger.first(full).map { $0.groups[1].trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        return Parsed(title: tidyTitle(ifBlank(t, full)), artist: bracketArtist ?? original)
    }

    /// 分 P 标题：「P1」「1」「01.mp4」这类没有信息的就用视频标题。
    static func partTitle(_ part: String, _ videoTitle: String) -> String {
        let p = Rx(#"\.(mp4|flv|mkv|m4a|mp3|wav)$"#, ignoreCase: true).replace(cleanNoise(plain(part)), with: "").trimmingCharacters(in: .whitespaces)
        if p.isEmpty || Rx(#"^[Pp]?\d{1,3}$"#).matches(p) { return videoTitle }
        return ifBlank(Rx(#"^\d{1,3}[.、\s_-]+"#).replace(p, with: ""), p)
    }
}
