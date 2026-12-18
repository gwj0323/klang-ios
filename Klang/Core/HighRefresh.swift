import UIKit

/// 实验性：强制高刷新率。
/// 系统平时会按画面内容自动在 10~120Hz 之间调，静止或简单动画时常降到 60Hz 甚至更低。
/// 打开后挂一个一直请求 120 帧的 CADisplayLink，让 ProMotion 屏幕保持在高刷新率，滑动和动画更跟手，代价是更耗电。
/// 不支持 ProMotion 的机型（以及开了“限制帧速率”的设备）上没有效果。
@MainActor
enum HighRefresh {
    private static var link: CADisplayLink?
    private final class Target: NSObject {
        @objc func tick(_ l: CADisplayLink) {}
    }
    private static let target = Target()

    static var maxFps: Int { UIScreen.main.maximumFramesPerSecond }

    static func apply(_ on: Bool) {
        if on, link == nil {
            let l = CADisplayLink(target: target, selector: #selector(Target.tick(_:)))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            l.add(to: .main, forMode: .common)
            link = l
        } else if !on, let l = link {
            l.invalidate()
            link = nil
        }
    }
}
