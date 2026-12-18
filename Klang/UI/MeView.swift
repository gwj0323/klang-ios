import SwiftUI

/// 平台的颜色和简称。
enum ServiceStyle {
    static func color(_ s: SongSource) -> Color {
        switch s {
        case .netease: return Color(red: 0.89, green: 0.16, blue: 0.20)
        case .qq: return Color(red: 0.12, green: 0.75, blue: 0.47)
        case .bili: return Color(red: 0.98, green: 0.45, blue: 0.62)
        case .local: return .gray
        }
    }

    static func glyph(_ s: SongSource) -> String {
        switch s {
        case .netease: return "网"
        case .qq: return "Q"
        case .bili: return "B"
        case .local: return "本"
        }
    }
}

/// 平台图标：已登录是平台色实心圆底 + 白字，带对勾角标；未登录是灰色带加号，点一下去登录。
struct ServiceIcon: View {
    var source: SongSource
    var connected: Bool
    var size: CGFloat = 44

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Circle().fill(connected ? ServiceStyle.color(source) : Color(.tertiarySystemFill))
                .frame(width: size, height: size)
                .overlay(
                    Text(ServiceStyle.glyph(source)).font(.system(size: size * 0.42, weight: .heavy, design: .rounded))
                        .foregroundStyle(connected ? .white : .secondary)
                )
            Image(systemName: connected ? "checkmark.circle.fill" : "plus.circle.fill")
                .font(.system(size: size * 0.36))
                .foregroundStyle(connected ? .green : .gray)
                .background(Circle().fill(Color(.systemBackground)).padding(1))
                .offset(x: 3, y: 3)
        }
    }
}

/// “我的”：账号卡片、我喜欢 / 最近播放、我的音乐、聆听、设置。对应安卓版 MeScreen。
struct MeView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let cloud = app.cloudPlaylists
        let likedCloud = cloud.first { $0.isLiked && $0.source == .netease } ?? cloud.first { $0.isLiked }
        let favorites = app.playlists.favorites
        List {
            Section { profile }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)

            Section {
                HStack(spacing: 12) {
                    tile("我喜欢", likedCloud.map { "\($0.trackCount) 首" } ?? "\(favorites?.songs.count ?? 0) 首", cover: likedCloud?.coverUrl ?? favorites?.songs.first?.coverUrl) {
                        if let likedCloud { app.push(.playlist(likedCloud)) } else { app.push(.localPlaylist(LocalPlaylist.favoritesId)) }
                    }
                    tile("最近播放", app.recent.first?.title ?? "还没有记录", cover: app.recent.first?.coverUrl) { app.push(.recent) }
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)

            Section("我的音乐") {
                row("歌单", "music.note.list", .red, value: "\(cloud.count + app.playlists.playlists.count) 个") {
                    app.tab = .library
                }
                row("本地音乐", "music.note.house", .green, value: app.localSongs.isEmpty ? nil : "\(app.localSongs.count) 首") {
                    app.settings.libraryDefaultView = LibraryTab.songs.rawValue
                    app.tab = .library
                }
                row("本地收藏", "heart", .orange, value: (favorites?.songs.count ?? 0) > 0 ? "\(favorites!.songs.count) 首" : nil) {
                    app.push(.localPlaylist(LocalPlaylist.favoritesId))
                }
                row("下载管理", "arrow.down.circle", .teal, value: app.downloads.items.isEmpty ? nil : "\(app.downloads.items.count) 首") {
                    app.push(.downloads)
                }
            }
            Section("聆听") {
                row("音效与均衡器", "slider.vertical.3", .blue, value: app.dsp.settings.enabled ? "已开启" : nil) { app.push(.effects) }
                row("听歌统计", "chart.bar.xaxis", .purple, value: nil) { app.push(.stats) }
            }
            Section("其他") {
                row("设置", "gearshape", .gray, value: nil) { app.push(.settings) }
            }
        }
        .navigationTitle("我的")
    }

    private var profile: some View {
        let name = app.neteaseAccount?.nickname ?? app.qqAccount?.nickname ?? app.biliAccount?.nickname
        let avatar = app.neteaseAccount?.avatarUrl ?? app.biliAccount?.avatarUrl
        let n = [app.neteaseAccount != nil, app.qqAccount != nil, app.biliAccount != nil].filter { $0 }.count
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                if let avatar {
                    RemoteImage(url: avatar, size: 64, cornerRadius: 32).frame(width: 64, height: 64)
                } else {
                    Image(systemName: "person.crop.circle.fill").font(.system(size: 60)).foregroundStyle(.tertiary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name ?? "未登录").font(.title2.bold()).lineLimit(1)
                    Text(n == 0 ? "点下面的图标登录音乐平台" : "已连接 \(n) 个音乐平台").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 16) {
                ForEach([SongSource.netease, .qq, .bili], id: \.self) { s in
                    let connected = app.account(s) != nil
                    Button { if !connected { app.push(.login(s)) } } label: { ServiceIcon(source: s, connected: connected) }
                        .buttonStyle(BouncyStyle(scale: 0.9))
                        .accessibilityLabel(connected ? "\(s.label) 已登录" : "登录\(s.label)")
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private func tile(_ title: String, _ subtitle: String, cover: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                RemoteImage(url: cover, size: 52, cornerRadius: 10).frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(BouncyStyle(scale: 0.96))
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
    }

    private func row(_ title: String, _ icon: String, _ color: Color, value: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30).background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(title).foregroundStyle(.primary)
                Spacer()
                if let value { Text(value).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
    }
}

struct PlaylistRow: View {
    var p: CloudPlaylist

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RemoteImage(url: p.coverUrl, size: 56, cornerRadius: 12).frame(width: 56, height: 56)
                if p.isLiked { Image(systemName: "heart.fill").foregroundStyle(.white).shadow(radius: 3) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.body).lineLimit(1)
                Text("\(p.source.badge) · \(p.trackCount) 首").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
    }
}

/// 设置，对应安卓版 SettingsScreens：账号、音质、播放、歌词、下载、外观、存储、关于。
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var confirmLogout: SongSource?
    @State private var confirmHistory = false

    var body: some View {
        @Bindable var s = app.settings
        Form {
            Section("账号") {
                ForEach([SongSource.netease, .qq, .bili], id: \.self) { src in
                    if let acc = app.account(src) {
                        HStack(spacing: 12) {
                            ServiceIcon(source: src, connected: true, size: 34)
                            VStack(alignment: .leading) {
                                Text(acc.name)
                                Text(src.label).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("退出", role: .destructive) { confirmLogout = src }.buttonStyle(.borderless)
                        }
                    } else {
                        Button { app.push(.login(src)) } label: {
                            HStack(spacing: 12) {
                                ServiceIcon(source: src, connected: false, size: 34)
                                Text("登录\(src.label)")
                            }
                        }
                    }
                }
            }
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
            } header: { Text("音质") } footer: { Text("取不到所选音质时会自动降一档。高音质需要对应平台的会员。") }
            Section("播放") {
                Toggle("自动续播相似歌曲", isOn: $s.autoContinue)
                Toggle("播放 / 暂停淡入淡出", isOn: $s.fadePlayPause)
                Toggle("拔出耳机时暂停", isOn: $s.pauseOnNoisy)
                Toggle("与其他应用同时播放", isOn: $s.mixWithOthers)
                    .onChange(of: s.mixWithOthers) { _, _ in app.player.configureSession() }
                Toggle("播放页保持屏幕常亮", isOn: $s.keepScreenOn)
                Button { app.push(.effects) } label: { Text("音效与均衡器") }
            }
            Section {
                Toggle("逐字歌词", isOn: $s.wordLyrics)
                    .onChange(of: s.wordLyrics) { _, _ in if let c = app.player.current { app.loadLyrics(c) } }
                Toggle("显示翻译", isOn: $s.showTranslation)
                Toggle("显示罗马音", isOn: $s.showRoma)
                Picker("歌词字号", selection: $s.lyricSize) {
                    Text("小").tag(0)
                    Text("中").tag(1)
                    Text("大").tag(2)
                }
                Toggle("锁屏显示歌词", isOn: $s.lyricsInNowPlaying)
                Toggle("本地歌曲在线匹配歌词", isOn: $s.onlineLyrics)
            } header: { Text("歌词") } footer: {
                Text("锁屏显示歌词会把锁屏、控制中心和车载蓝牙上的歌名换成当前这句歌词。在线匹配按歌名和歌手搜索网易云和 LRCLIB；本地歌曲旁边有同名 .lrc 时优先用它。")
            }
            Section("下载") {
                Toggle("只在 Wi-Fi 下下载", isOn: $s.downloadWifiOnly)
                Toggle("统一下载无损音质", isOn: $s.downloadQualityLossless)
                Button { app.push(.downloads) } label: { Text("下载管理") }
            }
            Section("外观与交互") {
                Picker("深色模式", selection: $s.themeMode) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
                Toggle("播放页颜色跟随封面", isOn: $s.coverTheme)
                Toggle("触感反馈", isOn: $s.haptics)
            }
            Section("数据") {
                Button { app.push(.storage) } label: { Text("存储空间") }
                Button("清除收听记录", role: .destructive) { confirmHistory = true }
            }
            Section {
                Link(destination: URL(string: "https://github.com/gwj0323/klang-ios")!) { Label("项目主页", systemImage: "info.circle") }
                Link(destination: URL(string: "https://github.com/gwj0323/klang-ios/releases")!) { Label("检查更新", systemImage: "arrow.down.circle") }
                Link(destination: URL(string: "https://github.com/gwj0323/klang-ios/blob/main/PRIVACY.md")!) { Label("隐私声明", systemImage: "hand.raised") }
                HStack {
                    Text("版本")
                    Spacer()
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "").foregroundStyle(.secondary)
                }
            } header: { Text("关于") } footer: { Text("第三方客户端，与网易云音乐、QQ 音乐、哔哩哔哩无关") }
        }
        .navigationTitle("设置")
        .confirmationDialog("退出\(confirmLogout?.label ?? "")？", isPresented: Binding(get: { confirmLogout != nil }, set: { if !$0 { confirmLogout = nil } }), titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { if let s = confirmLogout { app.logout(s) } }
        }
        .confirmationDialog("清除全部收听记录？听歌统计和最近播放会清空。", isPresented: $confirmHistory, titleVisibility: .visible) {
            Button("清除", role: .destructive) {
                Task {
                    await app.history.clear()
                    app.recent = []
                    app.showToast("已清除收听记录")
                }
            }
        }
    }
}
