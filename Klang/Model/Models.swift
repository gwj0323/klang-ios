import Foundation

enum SongSource: String, Codable, CaseIterable, Hashable {
    case local
    case netease
    case qq
    case bili

    var label: String {
        switch self {
        case .local: return "本地音乐"
        case .netease: return "网易云音乐"
        case .qq: return "QQ 音乐"
        case .bili: return "哔哩哔哩"
        }
    }

    /// 列表里的短标记。
    var badge: String {
        switch self {
        case .local: return ""
        case .netease: return "网易云"
        case .qq: return "QQ"
        case .bili: return "B站"
        }
    }
}

/// 一首歌：本地或云端。云端歌曲的播放地址在播放时按需解析（地址会过期），这里只存 ID。
struct Song: Codable, Hashable {
    var source: SongSource
    /// 网易云：歌曲 ID；QQ 音乐：歌曲 mid；B站：bvid/cid；本地：文件名
    var id: String
    var title: String
    var artist: String
    var album: String
    var durationMs: Int64
    var coverUrl: String? = nil
    /// 本地文件（相对应用目录的路径）
    var localPath: String? = nil
    /// QQ 音乐的媒体文件 mid
    var mediaMid: String? = nil
    var artistId: String? = nil
    var cloudAlbumId: String? = nil
    var vip: Bool = false
    var unavailable: Bool = false

    /// 全局唯一键（来源:ID）。
    var key: String { "\(source.rawValue):\(id)" }
    var isLocal: Bool { source == .local }

    var artistText: String { artist.isEmpty ? "未知歌手" : artist }
    /// 专辑和歌手同名时只写一遍（B站的“专辑”填的就是 UP 主）
    var subtitle: String { album.isEmpty || album == artist ? artistText : "\(artistText) · \(album)" }
}

struct CloudPlaylist: Codable, Hashable {
    var source: SongSource
    var id: String
    var name: String
    var trackCount: Int
    var coverUrl: String?
    var isLiked: Bool = false
    /// 卡片副标题：排行榜前三首、播放量等
    var subtitle: String = ""
}

struct Artist: Codable, Hashable {
    var source: SongSource
    var id: String
    var name: String
    var picUrl: String?
    var songCount: Int = 0
    var albumCount: Int = 0
    var brief: String = ""
}

struct Album: Codable, Hashable {
    var source: SongSource
    var id: String
    var name: String
    var artist: String
    var artistId: String? = nil
    var coverUrl: String?
    var publishDate: String = ""
    var trackCount: Int = 0
    var description: String = ""
}

struct ArtistPage: Hashable {
    var artist: Artist
    var hotSongs: [Song]
    var albums: [Album]
}

struct AlbumPage: Hashable {
    var album: Album
    var songs: [Song]
}

/// 歌词：普通逐行歌词、翻译、罗马音，外加单独一份逐字时间（增强 LRC）。
struct LyricBundle: Codable, Hashable {
    var lrc: String
    var trans: String = ""
    var roma: String = ""
    var words: String = ""

    var isEmpty: Bool {
        lrc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static let empty = LyricBundle(lrc: "")
}

struct Comment: Hashable {
    var nickname: String
    var avatarUrl: String?
    var content: String
    var likes: Int64
    var timeMs: Int64
    var replyTo: String?
}

/// 异步加载状态。
enum Load<T> {
    case idle
    case loading
    case done(T)
    case failed(String)

    var value: T? {
        if case .done(let v) = self { return v }
        return nil
    }

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
}

/// 扫码登录状态。
enum QrState: Equatable { case waiting, scanned, expired, success, error }

/// 一次轮询的结果。transient = 网络抖动这类临时失败：继续轮询。
struct QrPoll {
    var state: QrState
    var message: String = ""
    var transient: Bool = false
}

/// 二维码：要么是需要自己画成二维码的文本，要么是平台直接给的图片。
struct QrCode {
    var key: String
    var content: String? = nil
    var image: Data? = nil
}

struct Quality: Hashable {
    var key: String
    var label: String
}

/// 只认指定平台的域名：音频和封面只从对应平台下载。
enum NetGuard {
    private static let netease = ["126.net", "127.net", "163.com", "netease.com"]
    private static let qq = ["qq.com", "gtimg.cn", "qpic.cn"]
    private static let bili = ["bilibili.com", "hdslb.com", "bilivideo.com", "bilivideo.cn", "akamaized.net", "szbdyd.com", "biliapi.net", "biliimg.com"]

    static func isNetease(_ url: String?) -> Bool { matches(url, netease) }
    static func isQQ(_ url: String?) -> Bool { matches(url, qq) }
    static func isBili(_ url: String?) -> Bool { matches(url, bili) }

    private static func matches(_ url: String?, _ domains: [String]) -> Bool {
        guard let host = host(url) else { return false }
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static func host(_ url: String?) -> String? {
        guard let url, let r = url.range(of: "^https?://(?:[^@/?#]*@)?([^/:?#]+)", options: [.regularExpression, .caseInsensitive]) else { return nil }
        var s = String(url[r])
        if let at = s.lastIndex(of: "@") { s = String(s[s.index(after: at)...]) }
        s = s.replacingOccurrences(of: "^https?://", with: "", options: [.regularExpression, .caseInsensitive])
        return s.lowercased()
    }
}
