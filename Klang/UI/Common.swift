import SwiftUI
import UIKit
import ImageIO

// MARK: - 图片加载

/// 网络图片：内存缓存 + 磁盘缓存（URLCache），按显示尺寸缩小后再解码，滚动时不卡。
final class ImageLoader: @unchecked Sendable {
    static let shared = ImageLoader()

    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession

    private init() {
        memory.countLimit = 400
        // 大图一张就有几 MB，只按张数限制会占掉太多内存
        memory.totalCostLimit = 120 << 20
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 400 << 20,
                                directory: AppDirs.caches.appendingPathComponent("image_cache"))
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.httpAdditionalHeaders = ["User-Agent": NeteaseClient.userAgent]
        session = URLSession(configuration: cfg)
    }

    func cached(_ url: String?, size: CGFloat) -> UIImage? {
        guard let url else { return nil }
        return memory.object(forKey: "\(url)#\(Int(size))" as NSString)
    }

    /// 已缓存的任意尺寸里最大的一张（大图还没下好时先拿小图顶上）。
    func anyCached(_ url: String?) -> UIImage? {
        guard let url else { return nil }
        for s in [600, 400, 300, 200, 160, 140, 120, 100, 80, 64, 56, 52, 48, 44, 40] {
            if let m = memory.object(forKey: "\(url)#\(s)" as NSString) { return m }
        }
        return nil
    }

    func image(_ url: String?, size: CGFloat) async -> UIImage? {
        guard let url else { return nil }
        let key = "\(url)#\(Int(size))" as NSString
        if let m = memory.object(forKey: key) { return m }
        // 本地歌曲的内嵌封面（读标签时存到缓存目录）
        if url.hasPrefix("localart:") {
            let file = AppDirs.localArt.appendingPathComponent(String(url.dropFirst("localart:".count)))
            guard let data = try? Data(contentsOf: file), let img = Self.downsample(data, maxPixel: size * UIScreen.main.scale) else { return nil }
            memory.setObject(img, forKey: key, cost: Self.bytes(img))
            return img
        }
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u)
        if NetGuard.isBili(url) { req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer") }
        guard let (data, _) = try? await session.data(for: req) else { return nil }
        let px = size * UIScreen.main.scale
        let img = Self.downsample(data, maxPixel: px)
        if let img { memory.setObject(img, forKey: key, cost: Self.bytes(img)) }
        return img
    }

    private static func bytes(_ i: UIImage) -> Int { i.cgImage.map { $0.bytesPerRow * $0.height } ?? 0 }

    static func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, opts) else { return nil }
        let thumbOpts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixel),
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts) else { return UIImage(data: data) }
        return UIImage(cgImage: cg)
    }

    func clear() {
        memory.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }
}

/// 网络封面。没有图或加载中显示带音符的占位。
struct RemoteImage: View {
    var url: String?
    var size: CGFloat = 120
    var cornerRadius: CGFloat = 8
    @State private var image: UIImage?

    init(url: String?, size: CGFloat = 120, cornerRadius: CGFloat = 8) {
        self.url = url
        self.size = size
        self.cornerRadius = cornerRadius
        // 已缓存的图在第一帧就画出来，不先闪一下占位（播放页放大动画里很明显）
        _image = State(initialValue: ImageLoader.shared.cached(url, size: size))
    }

    var body: some View {
        // 先用 Color.clear 占住外面给的方框，图片在框里铺满再裁掉多出来的部分。
        // 直接对 scaledToFill 的图裁剪，裁的是图本身的大小，B站 16:9 的封面会溢出方框。
        Color(.secondarySystemFill)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note").font(.system(size: size * 0.3)).foregroundStyle(.tertiary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contentShape(Rectangle())
        .task(id: url) {
            if let c = ImageLoader.shared.cached(url, size: size) { image = c; return }
            image = nil
            let img = await ImageLoader.shared.image(url, size: size)
            // 已经换成别的图了：晚到的结果不能把新图盖掉
            if !Task.isCancelled { image = img }
        }
    }
}

struct Artwork: View {
    var song: Song?
    var size: CGFloat = 48
    var cornerRadius: CGFloat = 8

    var body: some View {
        RemoteImage(url: song?.coverUrl, size: size, cornerRadius: cornerRadius)
    }
}

// MARK: - 小组件

func formatDuration(_ ms: Int64) -> String {
    let s = max(0, ms / 1000)
    return String(format: "%d:%02d", s / 60, s % 60)
}

func greeting() -> String {
    switch Calendar.current.component(.hour, from: Date()) {
    case 5...10: return "早上好"
    case 11...13: return "中午好"
    case 14...17: return "下午好"
    default: return "晚上好"
    }
}

struct SectionTitle: View {
    var title: String
    var action: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        HStack {
            Text(title).font(.title2.bold())
            Spacer()
            if let action, let onAction {
                Button(action, action: onAction).font(.subheadline)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 8)
    }
}

/// 按下缩小回弹的按钮样式（对应安卓版 bouncyClick）。
struct BouncyStyle: ButtonStyle {
    var scale: CGFloat = 0.95
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

enum Haptics {
    @MainActor static func tap() {
        guard Settings.shared.haptics else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    @MainActor static func toggle() {
        guard Settings.shared.haptics else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
}

struct Skeleton: View {
    var width: CGFloat
    var height: CGFloat
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(0..<3, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(.secondarySystemFill))
                        .frame(width: width, height: height)
                }
            }
            .padding(.horizontal, 16)
        }
        .disabled(true)
    }
}

struct CenterMessage: View {
    var title: String
    var message: String? = nil
    var action: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Text(title).font(.headline)
            if let message { Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            if let action, let onAction {
                Button(action, action: onAction).buttonStyle(.borderedProminent).padding(.top, 8)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

/// 页面底部的提示条。
struct ToastView: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.subheadline)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
    }
}

// MARK: - 封面取色

/// 从封面取出的几种颜色（沉浸背景用）。
struct CoverPalette: Equatable {
    var colors: [Color]
    var accent: Color

    static let `default` = CoverPalette(
        colors: [Color(red: 0.17, green: 0.23, blue: 0.33), Color(red: 0.24, green: 0.36, blue: 0.46),
                 Color(red: 0.11, green: 0.18, blue: 0.27), Color(red: 0.32, green: 0.35, blue: 0.48)],
        accent: Color(red: 0.64, green: 0.79, blue: 0.93)
    )

    /// 把封面缩到 12×12，按四个象限取平均色并压暗；饱和度最高的像素提亮当强调色。
    static func from(_ image: UIImage) -> CoverPalette {
        let n = 12
        guard let cg = image.cgImage else { return .default }
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .default }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        func rgb(_ x: Int, _ y: Int) -> (CGFloat, CGFloat, CGFloat) {
            let i = (y * n + x) * 4
            return (CGFloat(px[i]) / 255, CGFloat(px[i + 1]) / 255, CGFloat(px[i + 2]) / 255)
        }
        var quads: [UIColor] = []
        for (qx, qy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            for y in (qy * n / 2)..<((qy + 1) * n / 2) {
                for x in (qx * n / 2)..<((qx + 1) * n / 2) {
                    let c = rgb(x, y); r += c.0; g += c.1; b += c.2
                }
            }
            let cnt = CGFloat(n * n / 4)
            quads.append(UIColor(red: r / cnt, green: g / cnt, blue: b / cnt, alpha: 1))
        }
        var best = UIColor.white
        var bestSat: CGFloat = -1
        for y in 0..<n {
            for x in 0..<n {
                let c = rgb(x, y)
                let mx = max(c.0, c.1, c.2), mn = min(c.0, c.1, c.2)
                let sat = mx == 0 ? 0 : (mx - mn) / mx
                if sat * mx > bestSat { bestSat = sat * mx; best = UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1) }
            }
        }
        func adjust(_ c: UIColor, maxB: CGFloat, minB: CGFloat, satScale: CGFloat) -> Color {
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            return Color(hue: h, saturation: min(0.85, s * satScale), brightness: min(maxB, max(minB, b)))
        }
        return CoverPalette(
            colors: quads.map { adjust($0, maxB: 0.42, minB: 0.16, satScale: 0.95) },
            accent: adjust(best, maxB: 1, minB: 0.85, satScale: 0.8)
        )
    }
}

// MARK: - 流动背景

/// 流动背景的时间：一点一点往前加。直接用“总时长 × 快慢”的话，暂停的一瞬间整个背景会跳到别处。
private final class FlowClock {
    private var t = 0.0
    private var last: Date?

    func advance(to d: Date, rate: Double) -> Double {
        if let last { t += min(0.2, max(0, d.timeIntervalSince(last))) * rate }
        last = d
        return t
    }
}

/// 几团大的径向渐变沿各自轨迹缓慢漂移；播放时流动，暂停时减速。
struct FluidBackground: View {
    var palette: CoverPalette
    var playing: Bool
    /// false 时画静止的一帧（播放页打开动画期间）
    var animating: Bool = true
    @State private var clock = FlowClock()

    var body: some View {
        // 暂停时动得很慢，每秒 10 帧就够，省电
        TimelineView(.animation(minimumInterval: playing ? 1 / 30 : 1 / 10, paused: !animating)) { tl in
            let t = clock.advance(to: tl.date, rate: playing ? 1 : 0.25)
            Canvas { ctx, size in
                let w = size.width, h = size.height
                let c = palette.colors
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.055, green: 0.067, blue: 0.086)))
                ctx.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(Gradient(colors: [c[2], c[0]]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
                func blob(_ color: Color, _ cx: Double, _ cy: Double, _ r: Double) {
                    let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: rect), with: .radialGradient(
                        Gradient(colors: [color.opacity(0.85), color.opacity(0)]),
                        center: CGPoint(x: cx, y: cy), startRadius: 0, endRadius: r))
                }
                let r = max(w, h) * 0.65
                blob(c[1], w * (0.3 + 0.25 * sin(t * 0.13)), h * (0.25 + 0.15 * cos(t * 0.11)), r)
                blob(c[3], w * (0.75 + 0.2 * cos(t * 0.09)), h * (0.55 + 0.2 * sin(t * 0.07)), r * 0.9)
                blob(c[0], w * (0.4 + 0.3 * sin(t * 0.05 + 2)), h * (0.85 + 0.1 * cos(t * 0.12)), r * 0.8)
                blob(c[2], w * (0.85 + 0.1 * sin(t * 0.08 + 1)), h * (0.1 + 0.1 * sin(t * 0.1)), r * 0.7)
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.28)))
            }
        }
        .ignoresSafeArea()
    }
}
