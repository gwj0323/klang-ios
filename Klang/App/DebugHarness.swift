#if DEBUG
import AVFoundation
import SwiftUI

/// 模拟器自检用，只编进调试版：启动参数 -debugScreen 直接打开某个页面，或跑一遍播放流程。
/// 假服务器：第一次只给一半就断线，之后按 Range 给剩下的。
final class DroppingProtocol: URLProtocol {
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var ranges: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let all = Self.body
        let range = request.value(forHTTPHeaderField: "Range")
        Self.ranges.append(range ?? "-")
        let from = range.flatMap { Int($0.replacingOccurrences(of: "bytes=", with: "").split(separator: "-").first ?? "") } ?? 0
        var h = ["Content-Type": "audio/mp4", "Content-Length": "\(all.count - from)"]
        if range != nil { h["Content-Range"] = "bytes \(from)-\(all.count - 1)/\(all.count)" }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: range == nil ? 200 : 206, httpVersion: "HTTP/1.1", headerFields: h)!, cacheStoragePolicy: .notAllowed)
        if range == nil {
            client?.urlProtocol(self, didLoad: all.prefix(all.count / 2))
            // 稍等一下再断，让前半段先送到
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [self] in
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            }
        } else {
            client?.urlProtocol(self, didLoad: all.subdata(in: from..<all.count))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@MainActor
enum DebugHarness {
    static var screen: String? { UserDefaults.standard.string(forKey: "debugScreen") }
    private static var lines: [String] = []

    private static func log(_ s: String) {
        lines.append(s)
        let f = AppDirs.support.appendingPathComponent("selftest.txt")
        try? lines.joined(separator: "\n").write(to: f, atomically: true, encoding: .utf8)
    }

    private static func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    /// 等条件成立，返回用了几秒；超时返回 nil。
    private static func until(_ timeout: Double, _ ok: () -> Bool) async -> Double? {
        let t = Date()
        while Date().timeIntervalSince(t) < timeout {
            if ok() { return Date().timeIntervalSince(t) }
            await sleep(0.05)
        }
        return nil
    }

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        log("\(ok ? "PASS" : "FAIL") \(name) \(detail)")
    }

    static func open(_ app: AppModel) async {
        switch screen {
        case "search", "searchresult": app.tab = .search
        case "me": app.tab = .me
        case "library": app.tab = .library
        case "effects": app.tab = .me; app.push(.effects)
        case "settings": app.tab = .me; app.push(.settings)
        case "account": app.tab = .me; app.push(.settingsPage(.account))
        case "playback": app.tab = .me; app.push(.settingsPage(.playback))
        case "lyricsettings": app.tab = .me; app.push(.settingsPage(.lyrics))
        case "appearance": app.tab = .me; app.push(.settingsPage(.appearance))
        case "storage": app.tab = .me; app.push(.storage)
        case "downloads": app.tab = .me; app.push(.downloads)
        case "stats": app.tab = .me; app.push(.stats)
        case "bililogin": app.tab = .me; app.push(.login(.bili))
        case "playlist":
            _ = await until(12) { app.home.toplists.value?.isEmpty == false }
            if let p = app.home.toplists.value?.first { app.push(.playlist(p)) }
        case "biliplay":
            _ = await until(12) { app.home.biliHot.value?.isEmpty == false }
            if let songs = app.home.biliHot.value, !songs.isEmpty { app.play(songs, 0); app.nowPlayingOpen = true }
        case "nowplaying", "lyrics", "queue":
            _ = await until(12) { app.home.newSongs.value?.isEmpty == false }
            if let songs = app.home.newSongs.value, !songs.isEmpty { app.play(songs, 0); app.nowPlayingOpen = true }
        case "play":
            // 手势测试用：只放歌，播放页由测试自己点开
            _ = await until(45) { app.home.newSongs.value?.isEmpty == false }
            if let songs = app.home.newSongs.value, !songs.isEmpty { app.play(songs, 0) }
            _ = await until(15) { app.player.isPlaying }
            log("mini=\(app.transition.mini) art=\(app.transition.miniArt) screen=\(UIScreen.main.bounds.size)")
        case "resume":
            let at = app.player.restoredPositionMs
            app.player.seek(to: at + 5000)
            app.performQuickAction("resume")
            let t = await until(20) { app.player.isPlaying && app.player.positionMs > at + 5500 }
            check("restore and resume", t != nil, "saved=\(at) now=\(app.player.positionMs)")
            log("DONE")
        case "selftest": await selfTest(app)
        default: break
        }
    }

    private static func selfTest(_ app: AppModel) async {
        let p = app.player
        func playing(_ after: Int64 = 1500) -> Bool { p.isPlaying && !p.isBuffering && p.positionMs > after }
        func state() -> String { "song=\(p.current?.title.prefix(16) ?? "-") pos=\(p.positionMs) dur=\(p.durationMs) tag=\(p.qualityTag ?? "-") err=\(p.errorMessage ?? app.toast ?? "-")" }

        for _ in 0..<3 {
            _ = await until(15) { app.home.biliHot.value?.isEmpty == false }
            if app.home.biliHot.value?.isEmpty == false { break }
            log("INFO bili hot unavailable: \(app.home.biliHot)")
            app.refreshHome()
        }
        func usable(_ s: [Song]?) -> [Song] { Array((s ?? []).filter { !$0.unavailable && $0.durationMs > 60_000 && $0.durationMs < 420_000 }.prefix(8)) }
        var list = usable(app.home.biliHot.value)
        if list.count < 5 { list = usable(try? await app.bili.search("翻唱")); log("INFO using bili search") }
        if list.count < 5 {
            log("INFO using netease songs")
            // 有的歌在境外放不了，先挑出能取到地址的
            for s in usable(app.home.newSongs.value) + usable(app.home.newSongs.value?.reversed()) where !list.contains(where: { $0.key == s.key }) {
                if let i = await app.netease.streamInfo(s.id, quality: "standard"), !i.trial { list.append(s) }
            }
        }
        log("songs \(list.count) from \(list.first?.source.rawValue ?? "-")")
        guard list.count >= 5 else { log("FAIL not enough songs"); log("DONE"); return }

        app.play(list, 0)
        var t = await until(25) { playing() }
        check("bili starts", t != nil, "\(t ?? -1)s \(state())")

        let target = p.durationMs / 2
        p.seek(to: target)
        let right = p.positionMs
        await sleep(0.1)
        check("position does not jump back on seek", right >= target && p.positionMs >= target, "target=\(target) right-after=\(right) 100ms=\(p.positionMs)")
        check("current song in recents", app.recent.first?.key == p.current?.key)
        t = await until(20) { playing(target + 1500) }
        check("seek to middle", t != nil, "\(t ?? -1)s \(state())")

        p.next()
        t = await until(25) { p.current?.key == list[1].key && playing() }
        check("next", t != nil, "\(t ?? -1)s \(state())")

        // 放 6 秒让下一首的地址取好，再跳到结尾前 15 秒，看能不能自己接上
        await sleep(6)
        p.seek(to: p.durationMs - 15_000)
        t = await until(45) { p.current?.key == list[2].key }
        let switched = Date()
        let t2 = await until(20) { playing(300) }
        check("auto advance", t != nil && t2 != nil, "switch=\(t ?? -1)s sound-after=\(Date().timeIntervalSince(switched)) \(state())")

        p.pause()
        p.next()
        await sleep(1)
        t = await until(20) { p.current?.key == list[3].key && playing() }
        check("pause then next at once", t != nil, state())

        p.next(); p.previous(); p.next()
        t = await until(25) { playing() }
        check("rapid skipping", t != nil, state())

        p.setSpeed(1.5)
        p.pause(); await sleep(0.6); p.resume()
        let a = p.positionMs; await sleep(3); let b = p.positionMs
        check("speed kept after pause", b - a > 3600, "advanced \(b - a)ms in 3s")
        p.setSpeed(1)

        app.download([list[4]])
        t = await until(90) { app.downloads.keys.contains(list[4].key) }
        check("download", t != nil, "\(t ?? -1)s \(String(describing: app.downloads.tasks[list[4].key]))")
        check("download in library", app.librarySongs.contains { $0.key == list[4].key })
        app.play([list[4]], 0)
        t = await until(15) { playing() }
        check("downloaded file plays", t != nil && (p.currentAsset as? AVURLAsset)?.url.isFileURL == true, state())

        // 下到一半断线：应该从断的地方接着下，最后和原文件一模一样
        if let f = app.downloads.fileFor(list[4].key), let whole = try? Data(contentsOf: f) {
            DroppingProtocol.body = whole
            DroppingProtocol.ranges = []
            CachingLoader.testProtocol = DroppingProtocol.self
            let l = CachingLoader(remote: URL(string: "https://test.invalid/a.m4a")!, headers: [:], key: "selftest|drop")
            l.start()
            t = await until(20) { AudioCache.file(for: "selftest|drop") != nil }
            CachingLoader.testProtocol = nil
            let got = AudioCache.file(for: "selftest|drop").flatMap { try? Data(contentsOf: $0) }
            check("resume after connection drop", got == whole, "ranges=\(DroppingProtocol.ranges) size=\(got?.count ?? -1)/\(whole.count)")
            l.cancel()
        }

        // 断网：几首都取不到地址时停下来，恢复后点播放能接着放
        let resolver = p.resolver
        p.resolver = { _ in nil }
        p.play(list)
        t = await until(10) { !p.isPlaying && !p.isBuffering && p.index == 4 }
        await sleep(1)
        check("stops after repeated failures", t != nil && p.index == 4 && !p.isPlaying, state())
        p.resolver = resolver
        p.resume()
        t = await until(25) { playing() }
        check("play works after failure", t != nil && p.index == 4, state())

        // 取地址时点暂停，取到以后不能自己响
        p.resolver = { s in await sleep(1.5); return await resolver?(s) }
        p.play(list, startAt: 1)
        await sleep(0.3)
        p.pause()
        await sleep(6)
        check("pause while loading", !p.isPlaying && p.positionMs < 200, state())
        p.resume()
        t = await until(25) { playing() }
        check("resume after that", t != nil, state())
        p.resolver = resolver

        // 私人 FM 要登录，这里用假的补歌来源走同一套逻辑
        let old = p.onNearEnd
        var rest = Array(list[3...])
        p.onNearEnd = { _ in
            Task { @MainActor in
                await sleep(2)
                guard !rest.isEmpty else { return }
                p.append([rest.removeFirst()])
            }
        }
        p.play(Array(list[0..<3]), fm: true)
        for _ in 0..<3 { p.next(); await sleep(0.4) }
        t = await until(25) { p.index >= 3 && playing() }
        check("fm refills past three", t != nil, "index=\(p.index) count=\(p.queue.count) \(state())")
        p.onNearEnd = old

        app.play(list, 0)
        _ = await until(25) { playing() }
        app.sleepAfterCurrentSong()
        p.seek(to: p.durationMs - 5000)
        t = await until(30) { p.index == 1 && !p.isPlaying }
        await sleep(2)
        check("stop after current", t != nil && !p.isPlaying, state())

        if let s = app.home.newSongs.value?.first(where: { !$0.unavailable }) {
            app.play([s], 0)
            t = await until(40) { playing() }
            check("netease plays", t != nil, "\(state()) alt=\(app.altSource[s.key]?.rawValue ?? "-")")
            var ly = "none"
            if case .ready(let l) = app.lyrics { ly = "\(l.count) lines" } else if app.lyrics == .empty { ly = "empty" }
            log("INFO lyrics \(ly)")
        }

        // 缓存：等后台下完几首，再把上限调小，看会不会降下来
        await sleep(5)
        func files(_ part: Bool) -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: AudioCache.dir.path)) ?? []).filter { $0.hasSuffix(".part") == part }.count }
        let before = AudioCache.totalBytes()
        log("INFO cache files=\(files(false)) parts=\(files(true)) bytes=\(before)")
        check("no leftover parts", files(true) <= 2)
        app.settings.cacheLimitMb = 5
        AudioCache.trim()
        check("trim respects limit", AudioCache.totalBytes() < 5 * 1_048_576 + 12_000_000, "after=\(AudioCache.totalBytes()) files=\(files(false))")
        app.settings.cacheLimitMb = 2048

        // 留下能恢复的队列，给下一次启动用
        app.play(list, 1)
        _ = await until(25) { playing(8000) }
        p.pause()
        await sleep(2)
        log("DONE")
    }
}
#endif
