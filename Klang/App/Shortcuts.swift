import AppIntents
import UIKit

// MARK: - Siri 和快捷指令

/// 播放类操作都在后台完成，不打开 App。要等声音真的出来再返回，否则系统可能马上把 App 挂起。
@MainActor
private func waitUntilPlaying() async throws {
    let p = AppModel.shared.player
    for _ in 0..<200 {
        if p.isPlaying && !p.isBuffering { return }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    throw ShortcutError.failed
}

enum ShortcutError: Error, CustomLocalizedStringResourceConvertible {
    case nothingToResume, noLiked, noFm, failed

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .nothingToResume: return "还没有播放过歌曲"
        case .noLiked: return "还没有喜欢的歌曲"
        case .noFm: return "私人 FM 暂时没有内容，请确认已登录网易云音乐"
        case .failed: return "没能开始播放，请检查网络"
        }
    }
}

struct ResumeIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "继续播放"
    static var description = IntentDescription("接着播放上次的歌曲。")

    @MainActor
    func perform() async throws -> some IntentResult {
        guard AppModel.shared.resumeLast() else { throw ShortcutError.nothingToResume }
        try await waitUntilPlaying()
        return .result()
    }
}

struct PlayLikedIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放我喜欢的音乐"
    static var description = IntentDescription("播放“我喜欢”里的歌曲。")

    @MainActor
    func perform() async throws -> some IntentResult {
        guard await AppModel.shared.playLiked() else { throw ShortcutError.noLiked }
        try await waitUntilPlaying()
        return .result()
    }
}

struct PlayFmIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放私人 FM"
    static var description = IntentDescription("播放网易云音乐的私人 FM。")

    @MainActor
    func perform() async throws -> some IntentResult {
        guard await AppModel.shared.playFm() else { throw ShortcutError.noFm }
        try await waitUntilPlaying()
        return .result()
    }
}

struct PauseIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "暂停播放"
    static var description = IntentDescription("暂停正在播放的歌曲。")

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.player.pause()
        return .result()
    }
}

struct KlangShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ResumeIntent(), phrases: [
            "用\(.applicationName)继续播放",
            "\(.applicationName)继续播放",
        ], shortTitle: "继续播放", systemImageName: "play.fill")
        AppShortcut(intent: PlayLikedIntent(), phrases: [
            "用\(.applicationName)播放我喜欢的音乐",
            "用\(.applicationName)播放我喜欢",
            "\(.applicationName)播放我喜欢的音乐",
        ], shortTitle: "我喜欢的音乐", systemImageName: "heart.fill")
        AppShortcut(intent: PlayFmIntent(), phrases: [
            "用\(.applicationName)播放私人FM",
            "\(.applicationName)播放私人FM",
        ], shortTitle: "私人 FM", systemImageName: "dot.radiowaves.left.and.right")
    }
}

// MARK: - 长按桌面图标的快捷菜单

/// SwiftUI 没有直接给快捷菜单的回调，从场景代理里接。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // App 没在运行时点快捷菜单走这里
        if let item = options.shortcutItem { AppModel.shared.performQuickAction(item.type) }
        let c = UISceneConfiguration(name: nil, sessionRole: session.role)
        c.delegateClass = SceneDelegate.self
        return c
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor item: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        AppModel.shared.performQuickAction(item.type)
        completionHandler(true)
    }
}
