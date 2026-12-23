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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase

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
        // 播放页放在一层透明的全屏页里，系统自带的出现、消失动画都关掉，展开和收起由 PlayerContainer 自己画
        .fullScreenCover(isPresented: Binding(get: { app.transition.shown }, set: { if !$0 { setShown(false) } })) {
            PlayerContainer(app: app, open: app.nowPlayingOpen, outerScheme: scheme) { setShown(false) }
                .ignoresSafeArea()
                .preferredColorScheme(.dark)
                .presentationBackground(.clear)
        }
        .onChange(of: app.nowPlayingOpen) { _, open in if open { setShown(true) } }
        .sheet(isPresented: Binding(get: { app.addToPlaylistSongs != nil && !app.transition.shown }, set: { if !$0 { app.addToPlaylistSongs = nil } })) {
            AddToPlaylistSheet(songs: app.addToPlaylistSongs ?? [])
        }
        .onOpenURL { url in
            // 从其他 App “用 Klang 打开”的音频：复制进曲库
            if url.isFileURL { app.importFiles([url]) }
        }
        .onChange(of: phase) { _, p in
            if p == .active { app.becameActive() }
            if p == .background { app.player.saveState() }
        }
        .onChange(of: app.player.errorMessage) { _, msg in
            if let msg { app.showToast(msg); app.player.errorMessage = nil }
        }
        .task {
            // 从桌面快捷菜单冷启动时，界面出来之前就已经要求打开播放页了
            if app.nowPlayingOpen { setShown(true) }
            HighRefresh.apply(app.settings.forceHighRefresh)
            #if DEBUG
            await DebugHarness.open(app)
            #endif
        }
    }

    private func setShown(_ on: Bool) {
        guard app.transition.shown != on else { return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { app.transition.shown = on }
    }

    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 26.0, *) {
            ModernTabs()
        } else {
            LegacyTabs()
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
            base.tabViewBottomAccessory { MiniPlayer() }
        } else {
            base
        }
    }
}

/// iOS 17 / 18：普通标签栏，迷你播放条浮在标签栏上方。
struct LegacyTabs: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.tab) {
            TabStack(tab: .home) { HomeView() }.modifier(MiniPlayerInset())
                .tabItem { Label("首页", systemImage: "house.fill") }.tag(AppTab.home)
            TabStack(tab: .library) { LibraryView() }.modifier(MiniPlayerInset())
                .tabItem { Label("曲库", systemImage: "music.note.list") }.tag(AppTab.library)
            TabStack(tab: .me) { MeView() }.modifier(MiniPlayerInset())
                .tabItem { Label("我的", systemImage: "person.fill") }.tag(AppTab.me)
            TabStack(tab: .search) { SearchView() }.modifier(MiniPlayerInset())
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }.tag(AppTab.search)
        }
    }
}

private struct MiniPlayerInset: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if app.player.current != nil {
                MiniPlayer()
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
    @State private var dragX: CGFloat = 0

    var body: some View {
        let p = app.player
        MiniBarContent(dragX: dragX, onArtFrame: { app.transition.miniArt = $0 })
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { app.transition.mini = $0 }
            // 展开 / 收起期间由动画里的那份代替，两份不能同时看到
            .opacity(app.transition.shown ? 0 : 1)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("miniPlayer")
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

/// 迷你播放条的内容。展开动画的开头也画这一份，和真的播放条完全一样。
struct MiniBarContent: View {
    @Environment(AppModel.self) private var app
    var dragX: CGFloat = 0
    var artVisible = true
    var onArtFrame: ((CGRect) -> Void)? = nil

    var body: some View {
        let p = app.player
        HStack(spacing: 10) {
            Artwork(song: p.current, size: 40, cornerRadius: 8).frame(width: 40, height: 40)
                .opacity(artVisible ? 1 : 0)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onArtFrame?($0) }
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
    }
}
