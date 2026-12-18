import SwiftUI

/// 平台的颜色和简称。
enum ServiceStyle {
    static func color(_ s: SongSource) -> Color {
        switch s {
        case .netease: return Color(red: 0.925, green: 0.255, blue: 0.255)
        case .qq: return Color(red: 0.192, green: 0.761, blue: 0.486)
        case .bili: return Color(red: 0.984, green: 0.447, blue: 0.6)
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

/// 三个平台的单色图形，和安卓版 ServiceIcons 同一套 24×24 造型：
/// 网易云 = 圆环里卷起的音符，QQ 音乐 = 带弧形符尾的八分音符，B站 = 带天线的小电视。
struct ServiceGlyph: View {
    var source: SongSource
    var color: Color

    var body: some View {
        Canvas { ctx, size in
            let k = min(size.width, size.height) / 24
            ctx.scaleBy(x: k, y: k)
            let shading = GraphicsContext.Shading.color(color)
            func stroke(_ p: Path, _ w: CGFloat) {
                ctx.stroke(p, with: shading, style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            }
            switch source {
            case .netease:
                stroke(Self.arc(c: CGPoint(x: 12.03, y: 12.58), r: 7.6, from: 234.4, to: -45), 2)
                stroke(Self.arc(c: CGPoint(x: 11.4, y: 13.4), r: 2.5, from: 0, to: 270), 2)
                var stem = Path()
                stem.move(to: CGPoint(x: 13.9, y: 13.4))
                stem.addLine(to: CGPoint(x: 13.9, y: 8.4))
                stem.addCurve(to: CGPoint(x: 10.6, y: 5.3), control1: CGPoint(x: 13.9, y: 6.3), control2: CGPoint(x: 12.6, y: 5.1))
                stroke(stem, 2)
            case .qq:
                ctx.fill(Path(ellipseIn: CGRect(x: 6.5, y: 13.8, width: 5.6, height: 5.2)), with: shading)
                var p = Path()
                p.move(to: CGPoint(x: 12, y: 16.4))
                p.addLine(to: CGPoint(x: 12, y: 4.8))
                p.addCurve(to: CGPoint(x: 16.1, y: 9.1), control1: CGPoint(x: 12.5, y: 7.0), control2: CGPoint(x: 14.4, y: 8.0))
                p.addCurve(to: CGPoint(x: 17.0, y: 13.6), control1: CGPoint(x: 17.6, y: 10.1), control2: CGPoint(x: 17.9, y: 12.0))
                stroke(p, 2.2)
            case .bili:
                var p = Path()
                p.move(to: CGPoint(x: 8, y: 3.5)); p.addLine(to: CGPoint(x: 10.5, y: 6))
                p.move(to: CGPoint(x: 16, y: 3.5)); p.addLine(to: CGPoint(x: 13.5, y: 6))
                p.addRoundedRect(in: CGRect(x: 3, y: 6.5, width: 18, height: 13.5), cornerSize: CGSize(width: 3, height: 3))
                p.move(to: CGPoint(x: 8.5, y: 12)); p.addLine(to: CGPoint(x: 8.5, y: 13.5))
                p.move(to: CGPoint(x: 15.5, y: 12)); p.addLine(to: CGPoint(x: 15.5, y: 13.5))
                stroke(p, 2)
            case .local:
                break
            }
        }
    }

    /// 按角度逐点画圆弧（角度用屏幕坐标，y 朝下），从 from 线性走到 to，方向不会有歧义。
    private static func arc(c: CGPoint, r: CGFloat, from: Double, to: Double) -> Path {
        var p = Path()
        let steps = 48
        for i in 0...steps {
            let a = (from + (to - from) * Double(i) / Double(steps)) * .pi / 180
            let pt = CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}

/// 平台图标：已登录是平台色实心圆底 + 白色图形，带白底对勾角标；未登录是灰底灰图形，带加号角标。
struct ServiceIcon: View {
    var source: SongSource
    var connected: Bool
    var size: CGFloat = 44

    var body: some View {
        let tint = ServiceStyle.color(source)
        ZStack(alignment: .bottomTrailing) {
            Circle().fill(connected ? tint : Color(.tertiarySystemFill))
                .frame(width: size, height: size)
                .overlay(
                    ServiceGlyph(source: source, color: connected ? .white : Color(.secondaryLabel))
                        .frame(width: size * 0.62, height: size * 0.62)
                )
            Circle().fill(connected ? Color.white : Color(.systemGray))
                .frame(width: size * 0.4, height: size * 0.4)
                .overlay(
                    Image(systemName: connected ? "checkmark" : "plus")
                        .font(.system(size: size * 0.22, weight: .bold))
                        .foregroundStyle(connected ? tint : .white)
                )
                .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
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
        let favCount = favorites?.songs.count ?? 0
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                profile

                HStack(spacing: 12) {
                    tile("我喜欢", likedCloud.map { "\($0.trackCount) 首" } ?? (favCount > 0 ? "\(favCount) 首" : "收藏的歌曲"),
                         icon: "heart.fill", cover: likedCloud?.coverUrl ?? favorites?.songs.first?.coverUrl) {
                        if let likedCloud { app.push(.playlist(likedCloud)) } else { app.push(.localPlaylist(LocalPlaylist.favoritesId)) }
                    }
                    tile("最近播放", app.recent.first?.title ?? "还没有记录", icon: "clock.fill", cover: app.recent.first?.coverUrl) { app.push(.recent) }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                group("我的音乐") {
                    row("歌单", "music.note.list", Color(red: 0.9, green: 0.28, blue: 0.3), value: count(cloud.count + app.playlists.playlists.count, "个")) {
                        app.tab = .library
                    }
                    divider
                    row("本地音乐", "music.note.house", Color(red: 0.19, green: 0.64, blue: 0.42), value: count(app.localSongs.count, "首")) {
                        app.settings.libraryDefaultView = LibraryTab.songs.rawValue
                        app.tab = .library
                    }
                    divider
                    row("本地收藏", "heart", Color(red: 0.97, green: 0.42, blue: 0.08), value: count(favCount, "首")) {
                        app.push(.localPlaylist(LocalPlaylist.favoritesId))
                    }
                    divider
                    row("下载管理", "arrow.down.circle", Color(red: 0.07, green: 0.65, blue: 0.58), value: count(app.downloads.items.count, "首")) {
                        app.push(.downloads)
                    }
                }
                group("聆听") {
                    row("音效与均衡器", "slider.vertical.3", Color(red: 0, green: 0.56, blue: 1), value: app.dsp.settings.enabled ? "已开启" : nil) { app.push(.effects) }
                    divider
                    row("听歌统计", "chart.bar", Color(red: 0.56, green: 0.31, blue: 0.78), value: nil) { app.push(.stats) }
                }
                group("其他") {
                    row("设置", "gearshape", Color(red: 0.23, green: 0.25, blue: 0.29), value: nil) { app.push(.settings) }
                }
                Color.clear.frame(height: 24)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("我的")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { app.push(.settings) } label: { Image(systemName: "gearshape") }
                    .tint(.primary)
            }
        }
    }

    private func count(_ n: Int, _ unit: String) -> String? { n > 0 ? "\(n) \(unit)" : nil }

    private var divider: some View {
        Rectangle().fill(Color(.separator)).frame(height: 0.5).padding(.leading, 56)
    }

    /// 一组圆角卡片：组名在上，卡片里是若干行。
    private func group<C: View>(_ title: String, @ViewBuilder _ rows: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 16)
            VStack(spacing: 0) { rows() }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .padding(.horizontal, 16)
        .padding(.top, 22)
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
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    /// 带封面的大入口；没有封面时用浅色底加图标。
    private func tile(_ title: String, _ subtitle: String, icon: String, cover: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    if cover != nil {
                        RemoteImage(url: cover, size: 52, cornerRadius: 10)
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.15))
                        Image(systemName: icon).font(.title3).foregroundStyle(Color.accentColor)
                    }
                }
                .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(BouncyStyle(scale: 0.96))
        .foregroundStyle(.primary)
    }

    private func row(_ title: String, _ icon: String, _ color: Color, value: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                // 和“音乐”App 资料库一样：不加色块，只用强调色的线条图标
                Image(systemName: icon).font(.system(size: 19)).foregroundStyle(Color.accentColor)
                    .frame(width: 28)
                Text(title).font(.body)
                Spacer()
                if let value { Text(value).font(.subheadline).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .foregroundStyle(.primary)
    }
}

/// 列表行按下时整行变灰，不把文字染成强调色。
struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color(.systemFill) : .clear)
    }
}

/// 表单里“点进去”的一行：文字保持正文色，右边灰色箭头。
struct NavRow: View {
    var title: String
    var value: String? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if let value { Text(value).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
            }
            .contentShape(Rectangle())
        }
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
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
                            }
                            .contentShape(Rectangle())
                        }
                        .foregroundStyle(.primary)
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
                Toggle("放不了时自动换源", isOn: $s.autoSwitchSource)
                Toggle("播放 / 暂停淡入淡出", isOn: $s.fadePlayPause)
                Toggle("拔出耳机时暂停", isOn: $s.pauseOnNoisy)
                Toggle("与其他应用同时播放", isOn: $s.mixWithOthers)
                    .onChange(of: s.mixWithOthers) { _, _ in app.player.configureSession() }
                Toggle("播放页保持屏幕常亮", isOn: $s.keepScreenOn)
                NavRow(title: "音效与均衡器", value: app.dsp.settings.enabled ? "已开启" : nil) { app.push(.effects) }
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
                NavRow(title: "下载管理") { app.push(.downloads) }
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
            Section {
                Toggle("强制 120Hz 刷新率", isOn: $s.forceHighRefresh)
                    .onChange(of: s.forceHighRefresh) { _, v in HighRefresh.apply(v) }
            } header: { Text("实验性") } footer: {
                Text(HighRefresh.maxFps >= 120
                     ? "让屏幕一直保持 120Hz，滑动和动画更顺，但更耗电。系统设置里开了“限制帧速率”时无效。"
                     : "这台设备的屏幕最高 \(HighRefresh.maxFps)Hz，打开没有效果。")
            }
            Section("数据") {
                NavRow(title: "存储空间与缓存", value: app.settings.cacheLimitMb == 0 ? "不缓存音频" : nil) { app.push(.storage) }
                Button("清除收听记录", role: .destructive) { confirmHistory = true }
            }
            Section {
                Group {
                    Link(destination: URL(string: "https://github.com/gwj0323/klang-ios")!) { Label("项目主页", systemImage: "info.circle") }
                    Link(destination: URL(string: "https://github.com/gwj0323/klang-ios/releases")!) { Label("检查更新", systemImage: "arrow.down.circle") }
                    Link(destination: URL(string: "https://github.com/gwj0323/klang-ios/blob/main/PRIVACY.md")!) { Label("隐私声明", systemImage: "hand.raised") }
                }
                .foregroundStyle(.primary)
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
