import SwiftUI
import UIKit

/// 迷你播放条和播放页之间传位置用：展开动画从播放条的位置长大，封面从小封面的位置飞到大封面。
@MainActor
@Observable
final class PlayerTransition {
    /// 播放页这一层是否在屏幕上（包括展开、收起的过程）。这期间真正的播放条内容藏起来，由动画里的那份代替
    var shown = false
    /// 封面正由动画里的那张代替，播放页自己的大封面先藏起来
    var flying = false
    /// 播放页里大封面的位置（相对播放页左上角）
    @ObservationIgnored var cover: CGRect = .zero
    /// 停在歌词页
    @ObservationIgnored var onLyrics = false
    /// 封面 / 歌词那一块的位置：歌词页里在这块上下滑是滚动歌词，不收起
    @ObservationIgnored var pager: CGRect = .zero
    /// 迷你播放条和上面小封面的位置（屏幕坐标）
    @ObservationIgnored var mini: CGRect = .zero
    @ObservationIgnored var miniArt: CGRect = .zero
}

/// 播放页的外壳：自己做展开、收起和下拉，不用系统转场。
/// 放在一个没有动画、背景透明的 fullScreenCover 里，这样状态栏和弹出的菜单都照常。
/// 动画用 UIKit 一次性交给系统渲染进程去跑：展开时 App 正忙着搭播放页，逐帧由 SwiftUI 算会掉帧。
struct PlayerContainer: UIViewControllerRepresentable {
    var app: AppModel
    var open: Bool
    /// 外面页面的深浅色：动画开头的播放条要和真的那条一样
    var outerScheme: ColorScheme
    var onClosed: () -> Void

    func makeUIViewController(context: Context) -> PlayerStage {
        PlayerStage(app: app, outerScheme: outerScheme, onClosed: onClosed)
    }

    func updateUIViewController(_ vc: PlayerStage, context: Context) { vc.setOpen(open) }
}

final class PlayerStage: UIViewController, UIGestureRecognizerDelegate {
    private let app: AppModel
    private let outerStyle: UIUserInterfaceStyle
    private let onClosed: () -> Void

    private let dim = UIView()
    /// 从播放条长到全屏的那块，圆角和裁剪都在它身上
    private let card = UIView()
    private let tint = GradientView()
    private let art = UIImageView()
    private let artShadow = UIImageView()
    private var page: UIHostingController<AnyView>?
    private var mini: UIHostingController<AnyView>?

    private var wantOpen = true
    private var started = false
    private var moving = true
    /// 每次展开 / 收起加一，过期的动画结束回调不处理
    private var run = 0
    private var link: CADisplayLink?

    init(app: AppModel, outerScheme: ColorScheme, onClosed: @escaping () -> Void) {
        self.app = app
        outerStyle = outerScheme == .dark ? .dark : .light
        self.onClosed = onClosed
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        dim.backgroundColor = .black
        dim.alpha = 0
        card.clipsToBounds = true
        card.layer.cornerCurve = .continuous
        art.contentMode = .scaleAspectFill
        art.clipsToBounds = true
        art.layer.cornerCurve = .continuous
        art.layer.minificationFilter = .trilinear
        artShadow.image = Self.shadowImage
        art.isHidden = true
        artShadow.isHidden = true
        for v in [dim, card, artShadow, art] { view.addSubview(v) }
        card.addSubview(tint)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        start()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        start()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 上面盖着弹出页时也会走到这里，只在真的拆掉时清理
        if view.window == nil { link?.invalidate(); link = nil }
    }

    // MARK: 搭界面

    private var size: CGSize { view.bounds.size }

    private func start() {
        guard !started, let window = view.window, size.width > 0, size.height > 0 else { return }
        started = true
        let insets = window.safeAreaInsets

        dim.frame = view.bounds
        tint.frame = view.bounds
        let pal = app.settings.coverTheme ? (PaletteCache.get(app.player.current?.coverUrl) ?? .default) : .default
        tint.set(pal.colors[2], pal.colors[0])

        let e = EdgeInsets(top: insets.top, leading: 0, bottom: insets.bottom, trailing: 0)
        let p = host(AnyView(NowPlayingView(insets: e).environment(app)), frame: view.bounds)
        p.overrideUserInterfaceStyle = .dark
        page = p

        let from = miniRect
        let m = host(miniContent(artVisible: true), frame: CGRect(origin: .zero, size: from.size))
        m.overrideUserInterfaceStyle = outerStyle
        m.view.isUserInteractionEnabled = false
        m.view.accessibilityElementsHidden = true
        mini = m

        placeMini()
        p.view.layoutIfNeeded()
        waitForCover(4)
    }

    private func host(_ root: AnyView, frame: CGRect) -> UIHostingController<AnyView> {
        let h = UIHostingController(rootView: root)
        // 位置在动，不让系统跟着改安全区、重新排版；需要的边距由我们传进去
        h.safeAreaRegions = []
        h.view.backgroundColor = .clear
        h.view.frame = frame
        addChild(h)
        card.addSubview(h.view)
        h.didMove(toParent: self)
        return h
    }

    private func miniContent(artVisible: Bool) -> AnyView {
        AnyView(MiniBarContent(artVisible: artVisible).frame(maxWidth: .infinity, maxHeight: .infinity).environment(app))
    }

    /// 第一次打开要等排版完才知道大封面在哪，最多等几帧
    private func waitForCover(_ tries: Int) {
        if tries > 0, app.transition.cover.width <= 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in self?.waitForCover(tries - 1) }
            return
        }
        wantOpen ? expand() : close()
    }

    // MARK: 位置

    /// 取不到播放条位置时（比如从桌面快捷菜单直接打开），从屏幕底部长出来
    private var miniRect: CGRect {
        let m = app.transition.mini
        // 测到的是内容的高度，播放条本身更高一些（iOS 26 为 48，以前的版本为 56）
        let h: CGFloat = if #available(iOS 26.0, *) { 48 } else { 56 }
        if m.width > 60, m.height > 20, m.maxY <= size.height + 1 {
            return m.height < h ? m.insetBy(dx: 0, dy: (m.height - h) / 2) : m
        }
        return CGRect(x: 20, y: size.height - 144, width: size.width - 40, height: 50)
    }

    private var miniRadius: CGFloat {
        if #available(iOS 26.0, *) { return miniRect.height / 2 }
        return 16
    }

    /// 手机屏幕的圆角半径，按刘海 / 灵动岛的高度对应；和它一致时全屏那一下看不到边
    private var screenRadius: CGFloat {
        switch view.window?.safeAreaInsets.top ?? 0 {
        case 60...: return 62
        case 59...: return 55
        case 47...: return 47
        case 44...: return 39
        default: return 0
        }
    }

    private func placeMini() {
        let r = miniRect
        card.frame = r
        card.layer.cornerRadius = miniRadius
        page?.view.center = CGPoint(x: r.width / 2, y: size.height / 2)
        page?.view.alpha = 0
        tint.center = CGPoint(x: r.width / 2, y: size.height / 2)
        tint.alpha = 0
        dim.alpha = 0
    }

    private func placeFull() {
        card.frame = view.bounds
        card.layer.cornerRadius = screenRadius
        page?.view.center = CGPoint(x: size.width / 2, y: size.height / 2)
        tint.center = CGPoint(x: size.width / 2, y: size.height / 2)
        dim.alpha = 0.45
    }

    private func placeArt(_ r: CGRect, radius: CGFloat, shadow: CGFloat) {
        art.frame = r
        art.layer.cornerRadius = radius
        let pad = Self.shadowPad / Self.shadowSide * r.width
        artShadow.frame = r.insetBy(dx: -pad, dy: -pad)
        artShadow.alpha = shadow
    }

    /// 换上飞行的封面。停在歌词页、没有图时不飞，跟着播放条一起淡出淡入
    private func beginFlight(at r: CGRect, radius: CGFloat, shadow: CGFloat) {
        let t = app.transition
        let img = ImageLoader.shared.anyCached(app.player.current?.coverUrl)
        guard !t.onLyrics, t.cover.width > 0, t.miniArt.width > 0, let img else {
            endFlight()
            mini?.rootView = miniContent(artVisible: true)
            return
        }
        // 展开到一半就收起（或反过来）时封面已经在路上，接着飞，不重新摆位置
        // （刚展开完的交接期也重新摆：那时飞行的阴影正在淡出）
        if art.isHidden || !t.flying {
            art.image = img
            artShadow.layer.removeAllAnimations()
            UIView.performWithoutAnimation { placeArt(r, radius: radius, shadow: shadow) }
            art.isHidden = false
            artShadow.isHidden = false
        }
        t.flying = true
        mini?.rootView = miniContent(artVisible: false)
    }

    private func endFlight() {
        app.transition.flying = false
        art.isHidden = true
        artShadow.isHidden = true
    }

    // MARK: 展开和收起

    func setOpen(_ open: Bool) {
        guard open != wantOpen else { return }
        wantOpen = open
        guard started, page != nil else { return }
        open ? expand() : close()
    }

    private func expand() {
        run += 1
        let id = run
        moving = true
        keepHighRate(true)
        card.isUserInteractionEnabled = true
        beginFlight(at: app.transition.miniArt, radius: 8, shadow: 0)

        let flying = !art.isHidden
        glide(0.5) {
            self.placeFull()
            if flying { self.placeArt(self.app.transition.cover, radius: 14, shadow: 1) }
        } completion: {
            guard id == self.run else { return }
            self.moving = false
            self.keepHighRate(false)
            self.card.layer.cornerRadius = 0
            // 先让页面里的大封面显示出来，再拿掉飞过来的那张，中间不会空一帧；
            // 两边的阴影同时一进一出，不会叠深
            self.app.transition.flying = false
            self.fade(self.artShadow, 0, 0.15, 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                if id == self.run { self.endFlight() }
            }
        }
        fade(tint, 1, 0.08, 0)
        fade(mini?.view, 0, 0.12, 0)
        fade(page?.view, 1, 0.2, 0.05)
    }

    private func close() {
        run += 1
        let id = run
        moving = true
        keepHighRate(true)
        card.isUserInteractionEnabled = false
        if card.layer.cornerRadius == 0 { card.layer.cornerRadius = screenRadius }
        beginFlight(at: app.transition.cover.offsetBy(dx: 0, dy: card.frame.minY), radius: 14, shadow: 1)

        let flying = !art.isHidden
        glide(0.44) {
            let r = self.miniRect
            self.card.frame = r
            self.card.layer.cornerRadius = self.miniRadius
            self.page?.view.center = CGPoint(x: r.width / 2, y: self.size.height / 2)
            self.tint.center = CGPoint(x: r.width / 2, y: self.size.height / 2)
            self.dim.alpha = 0
            if flying { self.placeArt(self.app.transition.miniArt, radius: 8, shadow: 0) }
        } completion: {
            guard id == self.run else { return }
            self.keepHighRate(false)
            self.onClosed()
            self.app.transition.flying = false
        }
        fade(page?.view, 0, 0.18, 0.04)
        fade(mini?.view, 1, 0.16, 0.2)
        fade(tint, 0, 0.16, 0.22)
    }

    /// 位置和大小用系统弹出页的那条减速曲线：最后正好停在终点。弹簧的尾巴会被截断，结束时跳一个像素。
    private func glide(_ duration: Double, _ changes: @escaping () -> Void, completion: @escaping () -> Void) {
        let a = UIViewPropertyAnimator(duration: duration, controlPoint1: CGPoint(x: 0.32, y: 0.72), controlPoint2: CGPoint(x: 0, y: 1), animations: changes)
        a.isUserInteractionEnabled = true
        a.addCompletion { _ in completion() }
        a.startAnimation()
    }

    private func fade(_ v: UIView?, _ alpha: CGFloat, _ duration: Double, _ delay: Double) {
        UIView.animate(withDuration: duration, delay: delay, options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseInOut]) {
            v?.alpha = alpha
        }
    }

    // MARK: 下拉

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            endFlight()
            card.layer.cornerRadius = max(screenRadius, 20)
            follow(g.translation(in: view).y)
        case .changed:
            follow(g.translation(in: view).y)
        case .ended:
            if card.frame.minY > 170 || g.velocity(in: view).y > 900 { app.nowPlayingOpen = false } else { settleBack() }
        case .cancelled, .failed:
            settleBack()
        default: break
        }
    }

    private func follow(_ y: CGFloat) {
        guard !moving else { return }
        card.frame.origin.y = max(0, y)
        dim.alpha = 0.45 * (1 - min(1, card.frame.minY / size.height))
    }

    private func settleBack() {
        guard !moving else { return }
        let id = run
        UIView.animate(springDuration: 0.35, bounce: 0.05, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.card.frame.origin.y = 0
            self.dim.alpha = 0.45
        } completion: { done in
            if done, id == self.run, self.card.frame.minY == 0 { self.card.layer.cornerRadius = 0 }
        }
    }

    /// 只有明确往下拉才开始，左右翻页、滚动歌词不受影响
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let pan = g as? UIPanGestureRecognizer, !moving, wantOpen else { return false }
        let v = pan.velocity(in: view), t = pan.translation(in: view), p = pan.location(in: view)
        guard v.y > 0, v.y > abs(v.x) * 1.2 else { return false }
        return !(app.transition.onLyrics && app.transition.pager.contains(CGPoint(x: p.x - t.x, y: p.y - t.y)))
    }

    /// 翻页和滚动先等这边判断方向；不是往下拉会立刻让给它们
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other.view is UIScrollView && other is UIPanGestureRecognizer
    }

    // MARK: 杂项

    /// 动画期间让 ProMotion 屏幕保持高刷新率
    private func keepHighRate(_ on: Bool) {
        link?.invalidate()
        link = nil
        guard on else { return }
        let l = CADisplayLink(target: LinkTarget(), selector: #selector(LinkTarget.tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    private final class LinkTarget: NSObject {
        @objc func tick() {}
    }

    /// 封面的影子预先画成一张图，动画里只缩放它，不用每帧重算模糊
    static let shadowSide: CGFloat = 354
    static let shadowPad: CGFloat = 80
    static let shadowImage: UIImage = {
        let full = shadowSide + shadowPad * 2
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: full, height: full), format: f).image { c in
            // 只要影子、不要形状本身：形状画在图外面，用偏移把影子投回来
            let away = full * 2
            let r = CGRect(x: shadowPad - away, y: shadowPad, width: shadowSide, height: shadowSide)
            c.cgContext.setShadow(offset: CGSize(width: away, height: 12), blur: 48, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            UIColor.black.setFill()
            UIBezierPath(roundedRect: r, cornerRadius: 14).fill()
        }
    }()
}

/// 大封面的影子，和飞行时用的是同一张图，交接时看不出差别
struct CoverShadow: View {
    var visible: Bool

    var body: some View {
        GeometryReader { g in
            let pad = PlayerStage.shadowPad / PlayerStage.shadowSide * g.size.width
            Image(uiImage: PlayerStage.shadowImage)
                .resizable()
                .frame(width: g.size.width + pad * 2, height: g.size.height + pad * 2)
                .offset(x: -pad, y: -pad)
        }
        .opacity(visible ? 1 : 0)
        .animation(visible ? .easeInOut(duration: 0.15) : nil, value: visible)
        .allowsHitTesting(false)
    }
}

/// 卡片底色：和播放页背景同色的渐变，播放页淡入之前先垫着
private final class GradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    func set(_ top: Color, _ bottom: Color) {
        (layer as? CAGradientLayer)?.colors = [top, bottom].map { c -> CGColor in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
            // 播放页背景上压了一层 28% 的黑
            return UIColor(red: r * 0.72, green: g * 0.72, blue: b * 0.72, alpha: 1).cgColor
        }
    }
}
