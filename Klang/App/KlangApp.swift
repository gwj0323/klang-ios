import SwiftUI

@main
struct KlangApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .preferredColorScheme(app.settings.themeMode == "light" ? .light : app.settings.themeMode == "dark" ? .dark : nil)
        }
    }
}

/// 根视图：底部标签栏（首页 / 曲库 / 我的 + 单独的搜索）、迷你播放条、全屏播放页。
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Namespace private var coverNS

    var body: some View {
        @Bindable var app = app
        ZStack(alignment: .bottom) {
            tabs
            if let t = app.toast {
                ToastView(text: t)
                    .padding(.bottom, 140)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: app.toast)
        .fullScreenCover(isPresented: $app.nowPlayingOpen) {
            nowPlaying
        }
        .sheet(isPresented: Binding(get: { app.addToPlaylistSongs != nil && !app.nowPlayingOpen }, set: { if !$0 { app.addToPlaylistSongs = nil } })) {
            AddToPlaylistSheet(songs: app.addToPlaylistSongs ?? [])
        }
        .onOpenURL { url in
            // 从其他 App “用 Klang 打开”的音频：复制进曲库
            if url.isFileURL { app.importFiles([url]) }
        }
        .onChange(of: app.player.errorMessage) { _, msg in
            if let msg { app.showToast(msg); app.player.errorMessage = nil }
        }
        .task {
            HighRefresh.apply(app.settings.forceHighRefresh)
            // 自动化截图用：启动参数 -debugScreen 直接打开某个页面
            switch UserDefaults.standard.string(forKey: "debugScreen") {
            case "search": app.tab = .search
            case "me": app.tab = .me
            case "library": app.tab = .library
            case "effects": app.tab = .me; app.push(.effects)
            case "settings": app.tab = .me; app.push(.settings)
            case "bililogin": app.tab = .me; app.push(.login(.bili))
            case "biliplay":
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if let songs = app.home.biliHot.value, !songs.isEmpty {
                    app.play(songs, 0)
                    app.nowPlayingOpen = true
                }
            case "nowplaying", "lyrics":
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if let songs = app.home.newSongs.value, !songs.isEmpty {
                    app.play(songs, 0)
                    app.nowPlayingOpen = true
                }
            default: break
            }
        }
    }

    /// 和“音乐”App 一样：整条迷你播放条展开成播放页，关闭时缩回去。
    @ViewBuilder
    private var nowPlaying: some View {
        if #available(iOS 18.0, *) {
            NowPlayingView().navigationTransition(.zoom(sourceID: "miniplayer", in: coverNS))
        } else {
            NowPlayingView()
        }
    }

    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 26.0, *) {
            ModernTabs(coverNS: coverNS)
        } else {
            LegacyTabs(coverNS: coverNS)
        }
    }
}

/// 一个标签页的导航栈。
struct TabStack<Content: View>: View {
    @Environment(AppModel.self) private var app
    var tab: AppTab
    @ViewBuilder var content: () -> Content

    var body: some View {
        @Bindable var app = app
        NavigationStack(path: Binding(get: { app.paths[tab] ?? [] }, set: { app.paths[tab] = $0 })) {
            content()
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
    }
}

/// iOS 26：系统液态玻璃标签栏，滚动时收起；迷你播放条放在标签栏上方的附件位置。
@available(iOS 26.0, *)
struct ModernTabs: View {
    @Environment(AppModel.self) private var app
    var coverNS: Namespace.ID

    var body: some View {
        @Bindable var app = app
        let base = TabView(selection: $app.tab) {
            Tab("首页", systemImage: "house.fill", value: AppTab.home) {
                TabStack(tab: .home) { HomeView() }
            }
            Tab("曲库", systemImage: "music.note.list", value: AppTab.library) {
                TabStack(tab: .library) { LibraryView() }
            }
            Tab("我的", systemImage: "person.fill", value: AppTab.me) {
                TabStack(tab: .me) { MeView() }
            }
            Tab(value: AppTab.search, role: .search) {
                TabStack(tab: .search) { SearchView() }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)

        if app.player.current != nil {
            base.tabViewBottomAccessory { MiniPlayer(coverNS: coverNS) }
        } else {
            base
        }
    }
}

/// iOS 17 / 18：普通标签栏，迷你播放条浮在标签栏上方。
struct LegacyTabs: View {
    @Environment(AppModel.self) private var app
    var coverNS: Namespace.ID

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.tab) {
            TabStack(tab: .home) { HomeView() }.miniPlayerInset(coverNS)
                .tabItem { Label("首页", systemImage: "house.fill") }.tag(AppTab.home)
            TabStack(tab: .library) { LibraryView() }.miniPlayerInset(coverNS)
                .tabItem { Label("曲库", systemImage: "music.note.list") }.tag(AppTab.library)
            TabStack(tab: .me) { MeView() }.miniPlayerInset(coverNS)
                .tabItem { Label("我的", systemImage: "person.fill") }.tag(AppTab.me)
            TabStack(tab: .search) { SearchView() }.miniPlayerInset(coverNS)
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }.tag(AppTab.search)
        }
    }
}

extension View {
    func miniPlayerInset(_ ns: Namespace.ID) -> some View {
        modifier(MiniPlayerInset(coverNS: ns))
    }
}

private struct MiniPlayerInset: ViewModifier {
    @Environment(AppModel.self) private var app
    var coverNS: Namespace.ID

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if app.player.current != nil {
                MiniPlayer(coverNS: coverNS)
                    .frame(height: 56)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }
        }
    }
}

/// 迷你播放条：点按打开播放页，左右滑动切歌。
struct MiniPlayer: View {
    @Environment(AppModel.self) private var app
    var coverNS: Namespace.ID
    @State private var dragX: CGFloat = 0

    var body: some View {
        // 转场的起点是整条播放条，不只是小封面
        if #available(iOS 18.0, *) {
            bar.matchedTransitionSource(id: "miniplayer", in: coverNS)
        } else {
            bar
        }
    }

    private var bar: some View {
        let p = app.player
        return HStack(spacing: 10) {
            Artwork(song: p.current, size: 40, cornerRadius: 8).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(p.current?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(p.current?.artistText ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .offset(x: dragX)
            Spacer(minLength: 4)
            Button { Haptics.tap(); p.togglePlay() } label: {
                Image(systemName: p.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 36, height: 36)
            }
            Button { p.next() } label: {
                Image(systemName: "forward.fill").font(.body).frame(width: 32, height: 36)
            }
            .disabled(!p.hasNext)
        }
        .foregroundStyle(.primary)
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .contentShape(Rectangle())
        .onTapGesture { app.nowPlayingOpen = true }
        .gesture(
            DragGesture(minimumDistance: 20)
                .onChanged { v in if abs(v.translation.width) > abs(v.translation.height) { dragX = v.translation.width * 0.5 } }
                .onEnded { v in
                    if v.translation.width < -60 { p.next() } else if v.translation.width > 60 { p.previous() }
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dragX = 0 }
                }
        )
    }
}
