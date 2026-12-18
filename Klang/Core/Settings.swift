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

    static func sub(_ base: URL, _ name: String) -> URL {
        let u = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}
