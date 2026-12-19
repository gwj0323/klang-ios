import SwiftUI

/// 迷你播放条和播放页之间传位置用：展开动画从播放条的位置长大，封面从小封面的位置飞到大封面。
@MainActor
@Observable
final class PlayerTransition {
    /// 播放页这一层是否在屏幕上（包括展开、收起的过程）。这期间真正的播放条内容藏起来，由动画里的那份代替
    var shown = false
    /// 播放页里大封面的位置（相对播放页左上角）
    var cover: CGRect = .zero
    /// 停在歌词页
    var onLyrics = false
    /// 封面 / 歌词那一块的位置：歌词页里在这块上下滑是滚动歌词，不收起
    @ObservationIgnored var pager: CGRect = .zero
    /// 迷你播放条和上面小封面的位置（屏幕坐标）
    @ObservationIgnored var mini: CGRect = .zero
    @ObservationIgnored var miniArt: CGRect = .zero
}

/// 播放页的外壳：自己做展开、收起和下滑，不用系统转场。
/// 放在一个没有动画、背景透明的 fullScreenCover 里，这样状态栏和弹出的菜单都照常。
struct PlayerContainer: View {
    @Environment(AppModel.self) private var app
    /// 外面页面的深浅色：动画开头的播放条要和真的那条一样
    var outerScheme: ColorScheme
    var onClosed: () -> Void

    /// 0 = 迷你播放条，1 = 全屏
    @State private var progress: Double = 0
    @State private var dragY: CGFloat = 0
    @State private var moving = true

    var body: some View {
        GeometryReader { g in
            let i = g.safeAreaInsets
            let size = CGSize(width: g.size.width + i.leading + i.trailing, height: g.size.height + i.top + i.bottom)
            PlayerCard(progress: progress, dragY: dragY, size: size, insets: i, moving: moving,
                       mini: startRect(size, i), miniArt: app.transition.miniArt, outerScheme: outerScheme)
                .ignoresSafeArea()
        }
        .modifier(PullDown(
            canBegin: { start in !moving && app.nowPlayingOpen && !(app.transition.onLyrics && app.transition.pager.contains(start)) },
            onMove: { dragY = max(0, $0) },
            onEnd: { velocity in
                if dragY > 170 || velocity > 900 { app.nowPlayingOpen = false } else { settleBack() }
            },
            onCancel: { settleBack() }
        ))
        .onAppear {
            Task { @MainActor in
                // 等第一次排版完，知道大封面在哪再动
                try? await Task.sleep(nanoseconds: 30_000_000)
                if app.nowPlayingOpen { expand() } else { collapse() }
            }
        }
        .onChange(of: app.nowPlayingOpen) { _, open in open ? expand() : collapse() }
    }

    /// 取不到播放条位置时（比如从桌面快捷菜单直接打开），从屏幕底部长出来
    private func startRect(_ size: CGSize, _ i: EdgeInsets) -> CGRect {
        let m = app.transition.mini
        // 测到的是内容的高度，播放条本身更高一些（iOS 26 为 48，以前的版本为 56）
        let h: CGFloat = if #available(iOS 26.0, *) { 48 } else { 56 }
        if m.width > 60, m.height > 20, m.maxY <= size.height + 1 {
            return m.height < h ? m.insetBy(dx: 0, dy: (m.height - h) / 2) : m
        }
        return CGRect(x: 20, y: size.height - i.bottom - 110, width: size.width - 40, height: 50)
    }

    private func expand() {
        moving = true
        withAnimation(.spring(duration: 0.46, bounce: 0.0), completionCriteria: .logicallyComplete) {
            progress = 1
            dragY = 0
        } completion: {
            if app.nowPlayingOpen { moving = false }
        }
    }

    private func collapse() {
        moving = true
        withAnimation(.spring(duration: 0.42, bounce: 0.0), completionCriteria: .logicallyComplete) {
            progress = 0
            dragY = 0
        } completion: {
            if !app.nowPlayingOpen { onClosed() }
        }
    }

    private func settleBack() {
        withAnimation(.spring(duration: 0.35, bounce: 0.1)) { dragY = 0 }
    }
}

/// 下拉手势。iOS 18 起用 UIKit 的拖动手势：方向不是往下就根本不开始，左右翻页、滚动歌词不受影响。
private struct PullDown: ViewModifier {
    var canBegin: (CGPoint) -> Bool
    var onMove: (CGFloat) -> Void
    var onEnd: (CGFloat) -> Void
    var onCancel: () -> Void

    /// iOS 17 用：这次拖动是不是往下拉，nil 还没定
    @State private var pulling: Bool?
    @GestureState private var touching = false

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.gesture(PullDownPan(canBegin: canBegin, onMove: onMove, onEnd: onEnd, onCancel: onCancel))
        } else {
            content.simultaneousGesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .global)
                    .onChanged { v in
                        if pulling == nil {
                            pulling = v.translation.height > abs(v.translation.width) * 1.2 && canBegin(v.startLocation)
                        }
                        if pulling == true { onMove(v.translation.height - 8) }
                    }
                    .onEnded { v in
                        if pulling == true { onEnd(v.velocity.height) }
                        pulling = nil
                    }
                    .updating($touching) { _, s, _ in s = true }
            )
            .onChange(of: touching) { _, on in
                // 手势被系统中断时没有“松手”，这里把页面放回去
                guard !on else { return }
                Task { @MainActor in
                    await Task.yield()
                    if pulling == true { onCancel() }
                    pulling = nil
                }
            }
        }
    }
}

@available(iOS 18.0, *)
private struct PullDownPan: UIGestureRecognizerRepresentable {
    var canBegin: (CGPoint) -> Bool
    var onMove: (CGFloat) -> Void
    var onEnd: (CGFloat) -> Void
    var onCancel: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var canBegin: (CGPoint) -> Bool = { _ in false }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: nil), t = pan.translation(in: nil), p = pan.location(in: nil)
            return v.y > 0 && v.y > abs(v.x) * 1.2 && canBegin(CGPoint(x: p.x - t.x, y: p.y - t.y))
        }

        /// 翻页和滚动先等这边判断方向；不是往下拉会立刻让给它们
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView && other is UIPanGestureRecognizer
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.maximumNumberOfTouches = 1
        context.coordinator.canBegin = canBegin
        g.delegate = context.coordinator
        return g
    }

    func updateUIGestureRecognizer(_ g: UIPanGestureRecognizer, context: Context) {
        context.coordinator.canBegin = canBegin
    }

    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        switch g.state {
        case .began, .changed: onMove(g.translation(in: nil).y)
        case .ended: onEnd(g.velocity(in: nil).y)
        case .cancelled, .failed: onCancel()
        default: break
        }
    }
}

/// 动画的每一帧：一块圆角区域从播放条长到全屏，里面是播放页；播放条的内容淡出，封面单独飞过去。
private struct PlayerCard: View, Animatable {
    @Environment(AppModel.self) private var app
    var progress: Double
    var dragY: CGFloat
    var size: CGSize
    var insets: EdgeInsets
    var moving: Bool
    var mini: CGRect
    var miniArt: CGRect
    var outerScheme: ColorScheme

    var animatableData: AnimatablePair<Double, CGFloat> {
        get { AnimatablePair(progress, dragY) }
        set { progress = newValue.first; dragY = newValue.second }
    }

    private func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
    private func mix(_ a: CGRect, _ b: CGRect) -> CGRect {
        CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY), width: mix(a.width, b.width), height: mix(a.height, b.height))
    }
    private func ramp(_ from: Double, _ to: Double) -> Double { min(1, max(0, (progress - from) / (to - from))) }

    /// 手机屏幕的圆角半径，按刘海 / 灵动岛的高度对应；和它一致时全屏那一下看不到边
    private var screenRadius: CGFloat {
        switch insets.top {
        case 60...: return 62
        case 59...: return 55
        case 47...: return 47
        case 44...: return 39
        default: return 0
        }
    }

    var body: some View {
        let song = app.player.current
        let rect = mix(mini, CGRect(x: 0, y: dragY, width: size.width, height: size.height))
        let still = !moving && dragY == 0
        let barRadius: CGFloat = if #available(iOS 26.0, *) { mini.height / 2 } else { 16 }
        let radius = still ? 0 : mix(barRadius, max(screenRadius, dragY > 0 ? 20 : 0))
        let big = app.transition.cover
        // 停在歌词页时没有大封面，小封面跟着播放条一起淡出
        let flying = moving && !app.transition.onLyrics && big.width > 0 && miniArt.width > 0

        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.45 * progress * (1 - min(1, dragY / size.height)))

            ZStack(alignment: .topLeading) {
                cardColor(song).opacity(ramp(0, 0.12))

                NowPlayingView(insets: insets, hideCover: flying)
                    .frame(width: size.width, height: size.height)
                    .opacity(ramp(0.12, 0.6))
                    .offset(x: rect.midX - size.width / 2, y: rect.minY)
                    .allowsHitTesting(progress > 0.95)

                if progress < 0.3 {
                    MiniBarContent(artVisible: !flying)
                        .frame(width: mini.width, height: mini.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .opacity(1 - ramp(0, 0.22))
                        .environment(\.colorScheme, outerScheme)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                if flying {
                    let r = mix(miniArt, big.offsetBy(dx: 0, dy: dragY))
                    FlyingCover(url: song?.coverUrl)
                        .frame(width: r.width, height: r.height)
                        .clipShape(RoundedRectangle(cornerRadius: mix(8, 14), style: .continuous))
                        .shadow(color: .black.opacity(0.35 * progress), radius: 24 * progress, y: 12 * progress)
                        .offset(x: r.minX, y: r.minY)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipShape(CardShape(rect: rect, radius: radius))
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func cardColor(_ song: Song?) -> some View {
        let pal = app.settings.coverTheme ? (PaletteCache.get(song?.coverUrl) ?? .default) : .default
        return LinearGradient(colors: [pal.colors[2], pal.colors[0]], startPoint: .top, endPoint: .bottom).overlay(Color.black.opacity(0.28))
    }
}

/// 每帧直接给出位置和圆角的裁剪形状。静止时圆角为 0，等于不裁。
private struct CardShape: Shape {
    var rect: CGRect
    var radius: CGFloat
    func path(in _: CGRect) -> Path {
        radius <= 0 ? Path(rect) : Path(roundedRect: rect, cornerRadius: min(radius, rect.height / 2), style: .continuous)
    }
}

/// 飞行中的封面：只用已经在内存里的图，动画中不加载。
private struct FlyingCover: View {
    var url: String?
    var body: some View {
        Color(white: 0.35).overlay {
            if let img = ImageLoader.shared.anyCached(url) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").foregroundStyle(.white.opacity(0.5))
            }
        }
    }
}
