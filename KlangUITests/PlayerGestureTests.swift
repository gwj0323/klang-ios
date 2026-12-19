import XCTest

/// 播放页的手势：展开、短拖弹回、左右翻歌词、歌词页上下滚动不收起、下滑收起。
/// 只在模拟器上手动跑（simulator.yml 的 opening_only）。
final class PlayerGestureTests: XCTestCase {
    private let app = XCUIApplication()

    private func at(_ x: Double, _ y: Double) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    private func drag(_ from: (Double, Double), _ to: (Double, Double), velocity: XCUIGestureVelocity = .default, hold: Double = 0) {
        at(from.0, from.1).press(forDuration: 0.05, thenDragTo: at(to.0, to.1), withVelocity: velocity, thenHoldForDuration: hold)
        sleep(1)
    }

    private var lyricsTab: XCUIElement { app.buttons["歌词"] }
    private var coverTab: XCUIElement { app.buttons["封面"] }
    private var mini: XCUIElement { app.descendants(matching: .any)["miniPlayer"].firstMatch }

    private func open(_ step: String) {
        XCTAssertTrue(mini.waitForExistence(timeout: 5), "\(step)：没有迷你播放条")
        mini.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)).tap()
        XCTAssertTrue(lyricsTab.waitForExistence(timeout: 4), "\(step)：播放页没有打开")
        sleep(1)
    }

    private func assertClosed(_ step: String) {
        XCTAssertTrue(lyricsTab.waitForNonExistence(timeout: 4), "\(step)：播放页没有收起")
        XCTAssertTrue(mini.waitForExistence(timeout: 3), "\(step)：收起后迷你播放条没有出现")
    }

    func testGestures() {
        continueAfterFailure = true
        app.launchArguments = ["-debugScreen", "play", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(mini.waitForExistence(timeout: 40), "没有开始播放")
        sleep(6)

        open("点播放条")
        let top = coverTab.frame.minY

        drag((0.5, 0.35), (0.5, 0.45), velocity: .slow, hold: 0.5)
        XCTAssertTrue(lyricsTab.exists, "短拖不该收起")
        XCTAssertEqual(coverTab.frame.minY, top, accuracy: 1, "短拖松手后没有回到原位")

        drag((0.85, 0.4), (0.15, 0.4))
        XCTAssertTrue(lyricsTab.isSelected, "左滑没有翻到歌词")
        drag((0.5, 0.3), (0.5, 0.6))
        XCTAssertTrue(lyricsTab.exists && lyricsTab.isSelected, "在歌词上往下滑不该收起")
        drag((0.5, 0.6), (0.5, 0.3))
        XCTAssertTrue(lyricsTab.exists && lyricsTab.isSelected, "在歌词上往上滑不该有别的动作")
        drag((0.15, 0.4), (0.85, 0.4))
        XCTAssertTrue(coverTab.isSelected, "右滑没有翻回封面")

        drag((0.5, 0.35), (0.5, 0.7), velocity: .slow, hold: 1)
        assertClosed("下滑封面")

        open("再次打开")
        lyricsTab.tap()
        sleep(1)
        drag((0.3, 0.71), (0.3, 0.97), velocity: .slow, hold: 0.3)
        assertClosed("歌词页从歌名处下滑")

        open("第三次打开")
        app.swipeDown(velocity: .fast)
        assertClosed("快速下滑")

        open("第四次打开")
        app.buttons["收起播放页"].tap()
        assertClosed("点左上角箭头")
    }
}
