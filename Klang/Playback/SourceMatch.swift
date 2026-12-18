import Foundation

/// 换源时判断“是不是同一首歌”：歌名去掉括号里的版本说明后相同，歌手有重合，时长差不多。
/// B站的标题五花八门（“【4K】xxx 官方MV”之类），放宽成标题包含歌名、歌手或时长对得上其一。
enum SourceMatch {
    static func candidates(for song: Song, in list: [Song], loose: Bool) -> [Song] {
        let title = norm(song.title)
        guard !title.isEmpty else { return [] }
        let artists = artistSet(song.artist)
        return list.filter { c in
            guard !c.unavailable, c.key != song.key else { return false }
            let ct = norm(c.title)
            let titleOK = loose ? ct.contains(title) : (ct == title)
            guard titleOK else { return false }
            let hay = (c.artist + " " + c.title).lowercased()
            let artistOK = artists.isEmpty || artists.contains { hay.contains($0) }
            let tol: Int64 = loose ? 15_000 : 8_000
            let durOK = song.durationMs <= 0 || c.durationMs <= 0 || abs(song.durationMs - c.durationMs) <= tol
            return loose ? (durOK && (artistOK || song.durationMs > 0 && c.durationMs > 0)) : (artistOK && durOK)
        }
        // 时长最接近的排前面
        .sorted { abs($0.durationMs - song.durationMs) < abs($1.durationMs - song.durationMs) }
    }

    /// 小写，去掉各种括号及其中内容、空白和标点。
    static func norm(_ s: String) -> String {
        var out = ""
        var depth = 0
        for ch in s.lowercased() {
            if "(（[【<《".contains(ch) { depth += 1; continue }
            if ")）]】>》".contains(ch) { depth = max(0, depth - 1); continue }
            if depth > 0 { continue }
            if ch.isLetter || ch.isNumber { out.append(ch) }
        }
        return out
    }

    static func artistSet(_ s: String) -> [String] {
        s.lowercased()
            .split(whereSeparator: { "/、,&，".contains($0) })
            .map { $0.replacingOccurrences(of: "feat.", with: "").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
