import Foundation

struct LyricWord: Hashable {
    var startMs: Int64
    var endMs: Int64
    var text: String
}

/// 一行歌词。words 只在开启逐字歌词、而且这一行能和逐字数据对上时才有。
struct LyricLine: Hashable {
    var timeMs: Int64
    var text: String
    var translation: String? = nil
    var words: [LyricWord]? = nil
    var roma: String? = nil

    /// 逐字显示用的文本：各个字拼起来。
    var wordText: String {
        guard let words else { return text }
        return words.map(\.text).joined().trimmingCharacters(in: .whitespaces)
    }
}

/// LRC / 增强 LRC 解析，规则与安卓版 LrcParser 相同。
enum LrcParser {
    private static let timeTag = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#)
    private static let wordTag = try! NSRegularExpression(pattern: #"<(\d{1,3}):(\d{1,2}(?:\.\d{1,3})?)>"#)
    private static let offsetTag = try! NSRegularExpression(pattern: #"^\[offset:\s*([+-]?\d+)\s*\]"#, options: .caseInsensitive)

    private static let tolerance: Int64 = 800

    private struct Raw {
        var timeMs: Int64
        var text: String
        var words: [LyricWord]?
    }

    /// 解析一份 LRC；带 <mm:ss.xx> 逐字标记的行会同时给出 words。
    static func parse(_ text: String) -> [LyricLine] {
        var offsetMs: Int64 = 0
        var raw: [Raw] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let ns = line as NSString
            let full = NSRange(location: 0, length: ns.length)
            if let m = offsetTag.firstMatch(in: line, range: full) {
                offsetMs = Int64(ns.substring(with: m.range(at: 1))) ?? 0
                continue
            }
            let tags = timeTag.matches(in: line, range: full)
            if tags.isEmpty { continue }
            let stripped = timeTag.stringByReplacingMatches(in: line, range: full, withTemplate: "").trimmingCharacters(in: .whitespaces)
            let (body, words) = extractWords(stripped)
            if body.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            for tag in tags {
                let t = max(0, toMs(ns.substring(with: tag.range(at: 1)), ns.substring(with: tag.range(at: 2))) - offsetMs)
                let shifted = words?.map { LyricWord(startMs: $0.startMs - offsetMs, endMs: $0.endMs - offsetMs, text: $0.text) }
                raw.append(Raw(timeMs: t, text: body, words: shifted))
            }
        }
        // 稳定排序：同一时间戳保持原有先后（原文在前，译文在后）
        raw = raw.enumerated().sorted { a, b in
            a.element.timeMs != b.element.timeMs ? a.element.timeMs < b.element.timeMs : a.offset < b.offset
        }.map(\.element)

        var lines: [LyricLine] = []
        var i = 0
        while i < raw.count {
            let first = raw[i]
            var j = i + 1
            while j < raw.count && raw[j].timeMs == first.timeMs { j += 1 }
            let translation = (j - i >= 2 && raw[i + 1].text != first.text) ? raw[i + 1].text : nil
            lines.append(LyricLine(timeMs: first.timeMs, text: first.text, translation: translation, words: first.words))
            i = j
        }
        return lines
    }

    /// 解析整份歌词：先按普通 LRC 解析并挂上翻译 / 罗马音；开启逐字时再给能对上的行挂逐字时间。
    static func parseBundle(_ bundle: LyricBundle, wordByWord: Bool = true) -> [LyricLine] {
        let hasWordTag = wordTag.firstMatch(in: bundle.lrc, range: NSRange(location: 0, length: (bundle.lrc as NSString).length)) != nil
        let wordSource = bundle.words.isBlank ? (hasWordTag ? bundle.lrc : "") : bundle.words
        let baseSource = bundle.lrc.isBlank ? wordSource : bundle.lrc

        var lines = parse(baseSource).map { l -> LyricLine in var l = l; l.words = nil; return l }
        if lines.isEmpty { return lines }
        if !bundle.trans.isBlank {
            lines = attach(lines, parse(bundle.trans)) { l, t in var l = l; l.translation = t; return l }
        }
        if !bundle.roma.isBlank {
            lines = attach(lines, parse(bundle.roma)) { l, r in var l = l; l.roma = r; return l }
        }
        if !wordSource.isBlank {
            lines = attachWords(lines, parse(wordSource).filter { !($0.words ?? []).isEmpty })
            // 关掉逐字显示时也用逐字那份的时间，只是不逐字点亮
            if !wordByWord { lines = lines.map { l in var l = l; l.words = nil; return l } }
        }
        return lines
    }

    private static func attach(_ main: [LyricLine], _ extra: [LyricLine], _ apply: (LyricLine, String) -> LyricLine) -> [LyricLine] {
        if extra.isEmpty { return main }
        var j = 0
        return main.map { line in
            while j < extra.count - 1 && extra[j + 1].timeMs <= line.timeMs + tolerance { j += 1 }
            let e = extra[j]
            if abs(e.timeMs - line.timeMs) <= tolerance && e.text != line.text && !e.text.isBlank {
                return apply(line, e.text)
            }
            return line
        }
    }

    /// 比较用：去掉空白、标点，忽略大小写。
    private static func norm(_ s: String) -> String {
        String(s.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// 给普通行挂逐字时间，换句时间也改用逐字那份的。
    /// 网易云的逐行和逐字歌词是两次分别打的轴，常差零点几秒到一两秒；混着用会换句和点亮对不上。
    /// 按先后顺序把文字相同的行配对（重复的句子取时间最接近的）；配不上的行跟着前一句的差值一起挪。
    static func attachWords(_ main: [LyricLine], _ wordLines: [LyricLine]) -> [LyricLine] {
        let n = main.count, m = wordLines.count
        if n == 0 || m == 0 { return main }
        let a = main.map { norm($0.text) }
        let b = wordLines.map { norm($0.wordText) }
        func gain(_ i: Int, _ j: Int) -> Int64 {
            guard !a[i].isEmpty, a[i] == b[j] else { return 0 }
            return 20_000 - min(19_000, abs(main[i].timeMs - wordLines[j].timeMs))
        }
        // best[i][j]：main 从 i 起、wordLines 从 j 起能得到的最高分
        var best = Array(repeating: Array(repeating: Int64(0), count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                let g = gain(i, j)
                best[i][j] = max(best[i + 1][j], best[i][j + 1], g > 0 ? g + best[i + 1][j + 1] : 0)
            }
        }
        var out = main
        var shift: Int64?
        var waiting: [Int] = []
        var i = 0, j = 0
        while i < n {
            let g = j < m ? gain(i, j) : 0
            if g > 0, best[i][j] == g + best[i + 1][j + 1] {
                let w = wordLines[j]
                let s = w.timeMs - main[i].timeMs
                // 开头就配不上的行，用第一个配上的差值
                for k in waiting { out[k].timeMs = max(0, main[k].timeMs + s) }
                waiting = []
                shift = s
                out[i].timeMs = w.timeMs
                out[i].words = w.words
                i += 1
                j += 1
            } else if j < m, best[i][j] == best[i][j + 1] {
                j += 1
            } else {
                if let shift { out[i].timeMs = max(0, main[i].timeMs + shift) } else { waiting.append(i) }
                i += 1
            }
        }
        // 当前句是二分查找的，必须按时间排好
        return out.enumerated().sorted { x, y in
            x.element.timeMs != y.element.timeMs ? x.element.timeMs < y.element.timeMs : x.offset < y.offset
        }.map(\.element)
    }

    /// 当前应高亮的行：最后一个 timeMs <= positionMs 的行；还没到第一行时返回 -1。
    static func activeIndex(_ lines: [LyricLine], _ positionMs: Int64) -> Int {
        var lo = 0, hi = lines.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].timeMs <= positionMs { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }

    /// 增强 LRC 的逐字标记：<mm:ss.xx>字<mm:ss.xx>字…
    private static func extractWords(_ raw: String) -> (String, [LyricWord]?) {
        let ns = raw as NSString
        let tags = wordTag.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        if tags.isEmpty { return (raw, nil) }
        var words: [LyricWord] = []
        for (i, tag) in tags.enumerated() {
            let start = tag.range.location + tag.range.length
            let end = i + 1 < tags.count ? tags[i + 1].range.location : ns.length
            if end <= start { continue }
            let seg = ns.substring(with: NSRange(location: start, length: end - start))
            if seg.isEmpty { continue }
            let t0 = toMs(ns.substring(with: tag.range(at: 1)), ns.substring(with: tag.range(at: 2)))
            let t1 = i + 1 < tags.count ? toMs(ns.substring(with: tags[i + 1].range(at: 1)), ns.substring(with: tags[i + 1].range(at: 2))) : t0 + 500
            if seg.trimmingCharacters(in: .whitespaces).isEmpty, var last = words.popLast() {
                last.text += seg
                words.append(last)
                continue
            }
            words.append(LyricWord(startMs: t0, endMs: max(t1, t0 + 50), text: seg))
        }
        let text = words.map(\.text).joined().trimmingCharacters(in: .whitespaces)
        return (text, words.isEmpty ? nil : words)
    }

    private static func toMs(_ min: String, _ sec: String) -> Int64 {
        let m = Int64(min) ?? 0
        let s = Double(sec.replacingOccurrences(of: ":", with: ".")) ?? 0
        return m * 60_000 + Int64((s * 1000).rounded())
    }
}

extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
