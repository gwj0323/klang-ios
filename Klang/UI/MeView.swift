import SwiftUI

/// “我的”：账号卡片、常用入口、全部歌单；设置在右上角。
struct MeView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let lists = app.home.neteasePlaylists.value ?? []
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                accountCard
                HStack(spacing: 12) {
                    entry("我喜欢", "heart.fill", cover: lists.first(where: \.isLiked)?.coverUrl) {
                        if let liked = lists.first(where: \.isLiked) { app.push(.playlist(liked)) } else { app.push(.login(.netease)) }
                    }
                    entry("最近播放", "clock.fill", cover: app.recent.first?.coverUrl) { app.push(.recent) }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                if !lists.isEmpty {
                    SectionTitle(title: "网易云歌单")
                    ForEach(lists, id: \.id) { p in
                        Button { app.push(.playlist(p)) } label: { PlaylistRow(p: p) }
                            .buttonStyle(BouncyStyle(scale: 0.98))
                    }
                } else if app.home.neteasePlaylists.isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(30)
                }
                Color.clear.frame(height: 24)
            }
        }
        .navigationTitle("我的")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { app.push(.settings) } label: { Image(systemName: "gearshape") }
            }
        }
    }

    private var accountCard: some View {
        HStack(spacing: 14) {
            if let acc = app.neteaseAccount {
                RemoteImage(url: acc.avatarUrl, size: 60, cornerRadius: 30).frame(width: 60, height: 60)
                VStack(alignment: .leading, spacing: 2) {
                    Text(acc.nickname).font(.title3.bold())
                    Text("网易云音乐").font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                Image(systemName: "person.crop.circle.fill").font(.system(size: 56)).foregroundStyle(.tertiary)
                VStack(alignment: .leading, spacing: 6) {
                    Text("未登录").font(.title3.bold())
                    Button("登录网易云音乐") { app.push(.login(.netease)) }.buttonStyle(.bordered).controlSize(.small)
                }
            }
            Spacer()
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private func entry(_ title: String, _ icon: String, cover: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RemoteImage(url: cover, size: 48, cornerRadius: 10).frame(width: 48, height: 48)
                    Image(systemName: icon).foregroundStyle(.white).shadow(radius: 3)
                }
                Text(title).font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(BouncyStyle())
        .foregroundStyle(.primary)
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
                Text("\(p.trackCount) 首").font(.caption).foregroundStyle(.secondary)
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

/// 曲库：云端歌单（本地音乐导入在后续版本加入）。
struct LibraryView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let lists = app.home.neteasePlaylists.value ?? []
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if lists.isEmpty {
                    CenterMessage(title: "曲库还是空的", message: "登录网易云音乐后，这里会显示你的歌单。本地音乐导入会在后续版本加入。",
                                  action: app.neteaseAccount == nil ? "登录网易云音乐" : nil) { app.push(.login(.netease)) }
                        .padding(.top, 60)
                } else {
                    SectionTitle(title: "歌单")
                    ForEach(lists, id: \.id) { p in
                        Button { app.push(.playlist(p)) } label: { PlaylistRow(p: p) }.buttonStyle(BouncyStyle(scale: 0.98))
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .navigationTitle("曲库")
    }
}

/// 设置。
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var confirmLogout = false
    @State private var cacheText = ""

    var body: some View {
        @Bindable var s = app.settings
        Form {
            Section("账号") {
                if let acc = app.neteaseAccount {
                    HStack {
                        RemoteImage(url: acc.avatarUrl, size: 40, cornerRadius: 20).frame(width: 40, height: 40)
                        VStack(alignment: .leading) {
                            Text(acc.nickname)
                            Text("网易云音乐").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("退出登录", role: .destructive) { confirmLogout = true }
                    }
                } else {
                    Button { app.push(.login(.netease)) } label: { Label("登录网易云音乐", systemImage: "person.crop.circle.badge.plus") }
                }
            }
            Section("音质") {
                Picker("网易云音乐", selection: $s.neteaseQuality) {
                    ForEach(app.netease.qualities, id: \.key) { Text($0.label).tag($0.key) }
                }
            }
            Section("播放") {
                Toggle("自动续播", isOn: $s.autoContinue)
                Toggle("播放 / 暂停淡入淡出", isOn: $s.fadePlayPause)
                Toggle("拔出耳机时暂停", isOn: $s.pauseOnNoisy)
                Toggle("与其他应用同时播放", isOn: $s.mixWithOthers)
                    .onChange(of: s.mixWithOthers) { _, _ in app.player.configureSession() }
            }
            Section {
                Toggle("逐字歌词", isOn: $s.wordLyrics)
                    .onChange(of: s.wordLyrics) { _, _ in if let c = app.player.current { app.loadLyrics(c) } }
                Toggle("显示翻译", isOn: $s.showTranslation)
                Toggle("显示罗马音", isOn: $s.showRoma)
                Toggle("本地歌曲在线匹配歌词", isOn: $s.onlineLyrics)
            } header: { Text("歌词") } footer: { Text("在线匹配会按歌名和歌手搜索网易云和 LRCLIB 的歌词。") }
            Section("外观与交互") {
                Picker("深色模式", selection: $s.themeMode) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
                Toggle("触感反馈", isOn: $s.haptics)
            }
            Section("存储") {
                Button("清除图片缓存") {
                    ImageLoader.shared.clear()
                    app.showToast("已清除图片缓存")
                }
                Button("清除歌词缓存") {
                    try? FileManager.default.removeItem(at: AppDirs.support.appendingPathComponent("lyrics"))
                    app.showToast("已清除歌词缓存")
                }
            }
            Section {
                Link(destination: URL(string: "https://github.com/gwj0323/klang-ios")!) { Label("项目主页", systemImage: "info.circle") }
                Link(destination: URL(string: "https://github.com/gwj0323/klang-ios/releases")!) { Label("检查更新", systemImage: "arrow.down.circle") }
                HStack {
                    Text("版本")
                    Spacer()
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "").foregroundStyle(.secondary)
                }
            } header: { Text("关于") } footer: { Text("第三方客户端，与网易云音乐、QQ 音乐、哔哩哔哩无关") }
        }
        .navigationTitle("设置")
        .confirmationDialog("退出网易云音乐？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { app.logoutNetease() }
        }
    }
}
