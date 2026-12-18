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
    private static let wordWindow: Int64 = 2500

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
        if wordByWord && !wordSource.isBlank {
            lines = attachWords(lines, parse(wordSource).filter { !($0.words ?? []).isEmpty })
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

    /// 给普通行挂逐字时间：在 ±2.5 秒内找文字相同的逐字行，取时间最近的；每条逐字行只用一次。
    static func attachWords(_ main: [LyricLine], _ wordLines: [LyricLine]) -> [LyricLine] {
        if wordLines.isEmpty { return main }
        let keys = wordLines.map { norm($0.wordText) }
        var used = Array(repeating: false, count: wordLines.count)
        var from = 0
        return main.map { line in
            let key = norm(line.text)
            if key.isEmpty { return line }
            while from < wordLines.count && wordLines[from].timeMs < line.timeMs - wordWindow { from += 1 }
            var best = -1
            var bestDiff = Int64.max
            var k = from
            while k < wordLines.count && wordLines[k].timeMs <= line.timeMs + wordWindow {
                let diff = abs(wordLines[k].timeMs - line.timeMs)
                if !used[k] && keys[k] == key && diff < bestDiff { best = k; bestDiff = diff }
                k += 1
            }
            if best < 0 { return line }
            used[best] = true
            var l = line
            l.words = wordLines[best].words
            return l
        }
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
