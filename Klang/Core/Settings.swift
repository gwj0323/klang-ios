import Foundation
import Observation

/// 应用设置（UserDefaults，界面直接观察）。键名与安卓版一致。
@MainActor
@Observable
final class Settings {
    static let shared = Settings()

    @ObservationIgnored private let d = UserDefaults.standard

    var onlineLyrics: Bool { didSet { d.set(onlineLyrics, forKey: "online_lyrics") } }
    var neteaseQuality: String { didSet { d.set(neteaseQuality, forKey: "netease_quality") } }
    var qqQuality: String { didSet { d.set(qqQuality, forKey: "qq_quality") } }
    var biliQuality: String { didSet { d.set(biliQuality, forKey: "bili_quality") } }
    var showTranslation: Bool { didSet { d.set(showTranslation, forKey: "lyrics_translation") } }
    var wordLyrics: Bool { didSet { d.set(wordLyrics, forKey: "lyrics_word") } }
    var showRoma: Bool { didSet { d.set(showRoma, forKey: "lyrics_roma") } }
    var autoContinue: Bool { didSet { d.set(autoContinue, forKey: "auto_continue") } }
    var haptics: Bool { didSet { d.set(haptics, forKey: "haptics") } }
    var coverTheme: Bool { didSet { d.set(coverTheme, forKey: "cover_theme") } }
    /// system / light / dark
    var themeMode: String { didSet { d.set(themeMode, forKey: "theme_mode") } }
    var pauseOnNoisy: Bool { didSet { d.set(pauseOnNoisy, forKey: "pause_on_noisy") } }
    var mixWithOthers: Bool { didSet { d.set(mixWithOthers, forKey: "mix_with_others") } }
    var fadePlayPause: Bool { didSet { d.set(fadePlayPause, forKey: "fade_play_pause") } }
    var cacheLimitMb: Int { didSet { d.set(cacheLimitMb, forKey: "cache_limit_mb") } }
    var searchHistory: [String] { didSet { d.set(searchHistory, forKey: "search_history") } }
    /// 锁屏 / 控制中心 / 车载蓝牙的标题显示当前歌词
    var lyricsInNowPlaying: Bool { didSet { d.set(lyricsInNowPlaying, forKey: "lyrics_in_notification") } }
    /// 曲库默认显示的页面
    var libraryDefaultView: String { didSet { d.set(libraryDefaultView, forKey: "library_default_view") } }
    /// 搜索默认来源
    var searchSource: String { didSet { d.set(searchSource, forKey: "search_source") } }
    /// 歌词字号：0 小 / 1 中 / 2 大
    var lyricSize: Int { didSet { d.set(lyricSize, forKey: "lyric_size") } }
    /// 播放页保持屏幕常亮
    var keepScreenOn: Bool { didSet { d.set(keepScreenOn, forKey: "keep_screen_on") } }
    /// 只在 Wi-Fi 下下载
    var downloadWifiOnly: Bool { didSet { d.set(downloadWifiOnly, forKey: "download_wifi_only") } }
    /// 下载音质跟随播放音质；关闭后统一用无损
    var downloadQualityLossless: Bool { didSet { d.set(downloadQualityLossless, forKey: "download_lossless") } }
    /// 放不了或只有试听时，自动去其他平台找同一首
    var autoSwitchSource: Bool { didSet { d.set(autoSwitchSource, forKey: "auto_switch_source") } }
    /// 实验性：强制 120Hz
    var forceHighRefresh: Bool { didSet { d.set(forceHighRefresh, forKey: "force_high_refresh") } }

    private init() {
        let ud = UserDefaults.standard
        let b: (String, Bool) -> Bool = { k, def in ud.object(forKey: k) as? Bool ?? def }
        let s: (String, String) -> String = { k, def in ud.string(forKey: k) ?? def }
        onlineLyrics = b("online_lyrics", true)
        neteaseQuality = s("netease_quality", "lossless")
        qqQuality = s("qq_quality", "lossless")
        biliQuality = s("bili_quality", "lossless")
        showTranslation = b("lyrics_translation", true)
        wordLyrics = b("lyrics_word", true)
        showRoma = b("lyrics_roma", false)
        autoContinue = b("auto_continue", true)
        haptics = b("haptics", true)
        coverTheme = b("cover_theme", true)
        themeMode = s("theme_mode", "system")
        pauseOnNoisy = b("pause_on_noisy", true)
        mixWithOthers = b("mix_with_others", false)
        fadePlayPause = b("fade_play_pause", true)
        cacheLimitMb = ud.object(forKey: "cache_limit_mb") as? Int ?? 2048
        searchHistory = ud.stringArray(forKey: "search_history") ?? []
        lyricsInNowPlaying = b("lyrics_in_notification", false)
        libraryDefaultView = s("library_default_view", "playlists")
        searchSource = s("search_source", "netease")
        lyricSize = ud.object(forKey: "lyric_size") as? Int ?? 1
        keepScreenOn = b("keep_screen_on", false)
        downloadWifiOnly = b("download_wifi_only", false)
        downloadQualityLossless = b("download_lossless", false)
        forceHighRefresh = b("force_high_refresh", false)
        autoSwitchSource = b("auto_switch_source", true)
    }

    func quality(for source: SongSource) -> String {
        switch source {
        case .netease: return neteaseQuality
        case .qq: return qqQuality
        case .bili: return biliQuality
        case .local: return "lossless"
        }
    }
}

/// 应用私有目录。
enum AppDirs {
    static let support: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    static let caches: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]

    /// 本地音乐放在“文稿”里：在“文件”App 的“我的 iPhone › Klang”中可见，可以直接拖歌进来。
    static let documents: URL = {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    /// 离线下载（应用私有，不在“文件”里显示）
    static var downloads: URL { sub(support, "downloads") }
    static var localArt: URL { sub(caches, "local_art") }

    static func sub(_ base: URL, _ name: String) -> URL {
        let u = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}
