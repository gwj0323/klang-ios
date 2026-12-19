import SwiftUI

/// 设置里的子页。“下载与存储”是单独的 StorageView。
enum SettingsPage: Hashable {
    case account, playback, lyrics, appearance

    var title: String {
        switch self {
        case .account: return "账号"
        case .playback: return "播放与音质"
        case .lyrics: return "歌词"
        case .appearance: return "外观"
        }
    }
}

/// 设置首页：只放几个入口，具体选项在子页里。
struct SettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let n = [SongSource.netease, .qq, .bili].filter { app.account($0) != nil }.count
        Form {
            Section {
                NavRow(title: "账号", value: n == 0 ? "未登录" : "已登录 \(n) 个", icon: "person.crop.circle") { app.push(.settingsPage(.account)) }
            }
            Section {
                NavRow(title: "播放与音质", icon: "play.circle") { app.push(.settingsPage(.playback)) }
                NavRow(title: "歌词", icon: "quote.bubble") { app.push(.settingsPage(.lyrics)) }
                NavRow(title: "下载与存储", icon: "arrow.down.circle") { app.push(.storage) }
                NavRow(title: "外观", icon: "circle.lefthalf.filled") { app.push(.settingsPage(.appearance)) }
            }
            Section {
                Group {
                    Link("项目主页", destination: URL(string: "https://github.com/gwj0323/klang-ios")!)
                    Link("隐私声明", destination: URL(string: "https://github.com/gwj0323/klang-ios/blob/main/PRIVACY.md")!)
                    Link(destination: URL(string: "https://github.com/gwj0323/klang-ios/releases")!) {
                        HStack {
                            Text("检查更新")
                            Spacer()
                            Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "").foregroundStyle(.secondary)
                        }
                    }
                }
                .foregroundStyle(.primary)
            } header: { Text("关于") } footer: { Text("非官方客户端") }
        }
        .navigationTitle("设置")
    }
}

struct SettingsPageView: View {
    var page: SettingsPage

    var body: some View {
        Form {
            switch page {
            case .account: AccountSettings()
            case .playback: PlaybackSettings()
            case .lyrics: LyricSettings()
            case .appearance: AppearanceSettings()
            }
        }
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AccountSettings: View {
    @Environment(AppModel.self) private var app
    @State private var confirmLogout: SongSource?

    var body: some View {
        Section {
            ForEach([SongSource.netease, .qq, .bili], id: \.self) { src in
                if let acc = app.account(src) {
                    HStack(spacing: 12) {
                        ServiceIcon(source: src, connected: true, size: 34)
                        VStack(alignment: .leading) {
                            Text(acc.name)
                            Text(src.label).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("退出", role: .destructive) { confirmLogout = src }
                            .buttonStyle(.borderless)
                            .confirmationDialog("退出\(src.label)？", isPresented: Binding(get: { confirmLogout == src }, set: { if !$0 { confirmLogout = nil } }), titleVisibility: .visible) {
                                Button("退出登录", role: .destructive) { app.logout(src) }
                            }
                    }
                } else {
                    Button { app.push(.login(src)) } label: {
                        HStack(spacing: 12) {
                            ServiceIcon(source: src, connected: false, size: 34)
                            Text("登录\(src.label)")
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
                        }
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
    }
}

private struct PlaybackSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var s = app.settings
        Section {
            Picker("网易云音乐", selection: $s.neteaseQuality) {
                ForEach(app.netease.qualities, id: \.key) { Text($0.label).tag($0.key) }
            }
            Picker("QQ 音乐", selection: $s.qqQuality) {
                ForEach(app.qq.qualities, id: \.key) { Text($0.label).tag($0.key) }
            }
            Picker("哔哩哔哩", selection: $s.biliQuality) {
                ForEach(app.bili.qualities, id: \.key) { Text($0.label).tag($0.key) }
            }
        } header: { Text("音质") } footer: { Text("所选音质不可用时会自动降级。") }
        Section {
            NavRow(title: "音效与均衡器", value: app.dsp.settings.enabled ? "已开启" : nil) { app.push(.effects) }
        }
        Section {
            Toggle("自动续播相似歌曲", isOn: $s.autoContinue)
            Toggle("自动切换音源", isOn: $s.autoSwitchSource)
            Toggle("淡入淡出", isOn: $s.fadePlayPause)
        } header: { Text("播放") } footer: { Text("歌曲无法播放时，自动切换音源会在其他平台查找同一首。") }
        Section {
            Toggle("拔出耳机时暂停", isOn: $s.pauseOnNoisy)
            Toggle("与其他应用同时播放", isOn: $s.mixWithOthers)
                .onChange(of: s.mixWithOthers) { _, _ in app.player.configureSession() }
        }
    }
}

private struct LyricSettings: View {
    @Environment(AppModel.self) private var app
    @State private var confirmClear = false

    var body: some View {
        @Bindable var s = app.settings
        Section {
            Picker("字号", selection: $s.lyricSize) {
                Text("小").tag(0)
                Text("中").tag(1)
                Text("大").tag(2)
            }
            Toggle("逐字歌词", isOn: $s.wordLyrics)
                .onChange(of: s.wordLyrics) { _, _ in if let c = app.player.current { app.loadLyrics(c) } }
            Toggle("显示翻译", isOn: $s.showTranslation)
            Toggle("显示罗马音", isOn: $s.showRoma)
            Toggle("在锁屏上显示歌词", isOn: $s.lyricsInNowPlaying)
        }
        Section {
            Toggle("为本地歌曲查找歌词", isOn: $s.onlineLyrics)
        } footer: { Text("本地歌曲优先使用同名 .lrc 文件。") }
        Section {
            Button("清除所有歌词校准", role: .destructive) { confirmClear = true }
                .confirmationDialog("清除所有歌曲的歌词时间校准？", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("清除", role: .destructive) { app.clearAllLyricOffsets() }
                }
        } footer: { Text("很多歌的歌词都偏快或偏慢时，可以清除后重新试。") }
    }
}

private struct AppearanceSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var s = app.settings
        Section {
            Picker("深色模式", selection: $s.themeMode) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("深色").tag("dark")
            }
            Toggle("触感反馈", isOn: $s.haptics)
        }
        Section("播放页") {
            Toggle("颜色跟随封面", isOn: $s.coverTheme)
            Toggle("保持屏幕常亮", isOn: $s.keepScreenOn)
        }
        Section {
            Toggle("强制 120Hz 刷新率", isOn: $s.forceHighRefresh)
                .onChange(of: s.forceHighRefresh) { _, v in HighRefresh.apply(v) }
        } header: { Text("实验性") } footer: {
            Text(HighRefresh.maxFps >= 120 ? "会增加耗电。" : "此设备不支持 120Hz。")
        }
    }
}
