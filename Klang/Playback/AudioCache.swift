import Foundation
import AVFoundation
import CryptoKit

/// 在线歌曲的边播边存。对应安卓版 Media3 的 SimpleCache：
/// 播放时整首下载到临时文件，播放器从这份文件里读；下完就留在缓存目录，下次直接放本地文件。
/// 超过设置里的上限时，按最久没播的先删。
enum AudioCache {
    static let dir: URL = {
        let d = AppDirs.caches.appendingPathComponent("audio_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// 上限（MB）。0 = 不缓存。
    /// 和 Settings.cacheLimitMb 同一个键（安卓版也叫这个）；这里直接读，下载线程里也能用
    static var limitMB: Int { UserDefaults.standard.object(forKey: "cache_limit_mb") as? Int ?? 2048 }
    static var enabled: Bool { limitMB > 0 }

    static func name(_ key: String) -> String {
        Insecure.SHA1.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 已完整缓存的文件；顺便更新修改时间，当作“最近用过”。
    static func file(for key: String) -> URL? {
        let base = name(key)
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return nil }
        guard let f = items.first(where: { $0.deletingPathExtension().lastPathComponent == base && $0.pathExtension != "part" }) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.path)
        return f
    }

    static func totalBytes() -> Int64 { StorageUsage.size(dir) }

    static func clear() {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// 启动时调用：删掉上次没来得及清的半截文件，再按上限清一遍。
    static func cleanUp(before launched: Date) {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for u in items where u.pathExtension == "part" {
            let at = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if at < launched { try? FileManager.default.removeItem(at: u) }
        }
        trim()
    }

    /// 超出上限时从最久没用的开始删，正在写的 .part 不动。
    static func trim(keeping keep: URL? = nil) {
        let limit = Int64(limitMB) * 1024 * 1024
        let keys: [URLResourceKey] = [.contentModificationDateKey, .totalFileAllocatedSizeKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
        var files = items.filter { $0.pathExtension != "part" }.map { u -> (URL, Date, Int64) in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return (u, v?.contentModificationDate ?? .distantPast, Int64(v?.totalFileAllocatedSize ?? 0))
        }
        var total = files.reduce(0) { $0 + $1.2 }
        files.sort { $0.1 < $1.1 }
        for (u, _, size) in files where total > limit {
            if u == keep { continue }
            try? FileManager.default.removeItem(at: u)
            total -= size
        }
    }

    /// 播放器用的自定义地址：系统看到这个 scheme 才会把读取交给我们的 CachingLoader。
    static let scheme = "klangcache"
}

/// 把在线地址包成 AVAsset：整首顺序下载到 .part 文件，播放器的读请求从文件里取；
/// 跳到还没下到的位置时，单独发一个 Range 请求先顶上，整首下载照常继续。
final class CachingLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    let remote: URL
    let headers: [String: String]
    let key: String
    /// 所有状态都在这个队列上改；资源加载回调和网络回调也都派到这里
    let queue = DispatchQueue(label: "klang.audiocache")
    private lazy var session: URLSession = {
        let oq = OperationQueue()
        oq.underlyingQueue = queue
        oq.maxConcurrentOperationCount = 1
        let cfg = URLSessionConfiguration.default
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 20
        #if DEBUG
        if let p = Self.testProtocol { cfg.protocolClasses = [p] }
        #endif
        return URLSession(configuration: cfg, delegate: self, delegateQueue: oq)
    }()

    #if DEBUG
    /// 自检时用假服务器模拟下到一半断线
    static var testProtocol: URLProtocol.Type?
    #endif

    private var mainTask: URLSessionDataTask?
    private var partURL: URL
    private var writer: FileHandle?
    private var reader: FileHandle?
    private var downloaded: Int64 = 0
    private var total: Int64 = -1
    private var uti: String?
    private var ext = "mp3"
    private var finished = false
    private var failed: Error?
    private var cancelled = false

    private var pending: [AVAssetResourceLoadingRequest] = []
    /// 跳到远处时的临时 Range 请求：任务 -> 对应的读请求
    private var rangeTasks: [Int: AVAssetResourceLoadingRequest] = [:]

    init(remote: URL, headers: [String: String], key: String) {
        self.remote = remote
        self.headers = headers
        self.key = key
        // 文件名各不相同：同一首重新加载时，旧的收尾不会误删新的
        partURL = AudioCache.dir.appendingPathComponent(UUID().uuidString + ".part")
        super.init()
        let pathExt = remote.pathExtension.lowercased()
        if ["mp3", "m4a", "flac", "mp4", "m4s", "aac", "ogg"].contains(pathExt) { ext = pathExt == "m4s" ? "mp4" : pathExt }
    }

    /// 给播放器用的地址（把 https 换成自定义 scheme）。
    var assetURL: URL {
        var c = URLComponents(url: remote, resolvingAgainstBaseURL: false)!
        c.scheme = AudioCache.scheme
        return c.url ?? remote
    }

    func start() {
        queue.async { [self] in
            try? FileManager.default.removeItem(at: partURL)
            FileManager.default.createFile(atPath: partURL.path, contents: nil)
            writer = try? FileHandle(forWritingTo: partURL)
            reader = try? FileHandle(forReadingFrom: partURL)
            startMain()
        }
    }

    /// B 站的服务器不收整首请求（不带 Range 返回 567，备用服务器连 bytes=0- 也返回 403），
    /// 只能写明起止位置一段一段取。
    static let chunkSize: Int64 = 1024 * 1024
    private lazy var chunked = NetGuard.isBili(remote.absoluteString)
    private var chunkStart: Int64 = 0
    /// 断线后接着下的次数，收到新数据就清零
    private var retries = 0

    private func startMain() {
        var req = URLRequest(url: remote)
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        chunkStart = downloaded
        if chunked {
            req.setValue("bytes=\(downloaded)-\(downloaded + Self.chunkSize - 1)", forHTTPHeaderField: "Range")
        } else if downloaded > 0 {
            req.setValue("bytes=\(downloaded)-", forHTTPHeaderField: "Range")
        }
        mainTask = session.dataTask(with: req)
        mainTask?.resume()
    }

    /// 从 “Content-Range: bytes 0-999/100141” 里取整首的大小。
    static func totalSize(_ h: HTTPURLResponse) -> Int64? {
        guard h.statusCode == 206, let s = h.value(forHTTPHeaderField: "Content-Range"), let last = s.split(separator: "/").last else { return nil }
        return Int64(last)
    }

    /// 换歌时调用：停下载、删半截文件（下完的已经挪走，不受影响）。
    func cancel() {
        queue.async { [self] in
            cancelled = true
            session.invalidateAndCancel()
            try? writer?.close()
            try? reader?.close()
            try? FileManager.default.removeItem(at: partURL)
            pending.forEach { if !$0.isFinished { $0.finishLoading(with: URLError(.cancelled)) } }
            pending.removeAll()
        }
    }

    // MARK: AVAssetResourceLoaderDelegate（在 queue 上回调）

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource req: AVAssetResourceLoadingRequest) -> Bool {
        // 已经换歌了：会话作废后再建任务会直接崩溃
        if cancelled { return false }
        if let data = req.dataRequest, uti != nil {
            let offset = data.requestedOffset
            // 离已下载的位置太远：单独取这一段，不等顺序下载
            if offset > downloaded + 1_500_000 && !finished {
                startRange(for: req, from: offset)
                return true
            }
        }
        pending.append(req)
        process()
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel req: AVAssetResourceLoadingRequest) {
        pending.removeAll { $0 === req }
        for (id, r) in rangeTasks where r === req {
            rangeTasks[id] = nil
            session.getAllTasks { $0.first { $0.taskIdentifier == id }?.cancel() }
        }
    }

    private func fillInfo(_ req: AVAssetResourceLoadingRequest) {
        guard let info = req.contentInformationRequest, let uti else { return }
        info.contentType = uti
        info.contentLength = total > 0 ? total : downloaded
        info.isByteRangeAccessSupported = true
    }

    /// 能从文件里给的就给；给满了就结束这个请求。
    private func process() {
        guard uti != nil else { return }
        pending.removeAll { req in
            if req.isCancelled { return true }
            fillInfo(req)
            guard let data = req.dataRequest else { req.finishLoading(); return true }
            let end: Int64 = data.requestsAllDataToEndOfResource
                ? (total > 0 ? total : Int64.max)
                : data.requestedOffset + Int64(data.requestedLength)
            var cur = data.currentOffset
            while cur < min(end, downloaded) {
                let n = min(min(end, downloaded) - cur, 512 * 1024)
                guard let chunk = read(cur, Int(n)), !chunk.isEmpty else { break }
                data.respond(with: chunk)
                cur += Int64(chunk.count)
            }
            if cur >= end || (finished && cur >= downloaded) {
                req.finishLoading()
                return true
            }
            if let failed {
                req.finishLoading(with: failed)
                return true
            }
            return false
        }
    }

    private func read(_ offset: Int64, _ count: Int) -> Data? {
        guard let reader else { return nil }
        do {
            try reader.seek(toOffset: UInt64(offset))
            return try reader.read(upToCount: count)
        } catch { return nil }
    }

    private func startRange(for req: AVAssetResourceLoadingRequest, from offset: Int64) {
        guard !cancelled else { return }
        var r = URLRequest(url: remote)
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        var end: Int64?
        if let d = req.dataRequest, !d.requestsAllDataToEndOfResource { end = d.requestedOffset + Int64(d.requestedLength) - 1 }
        // 分段取的服务器：这一段取完，再接着取下一段（见 didCompleteWithError）
        if chunked { end = min(end ?? Int64.max, offset + Self.chunkSize - 1, total > 0 ? total - 1 : Int64.max) }
        if let end {
            r.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
        } else {
            r.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }
        let t = session.dataTask(with: r)
        rangeTasks[t.taskIdentifier] = req
        fillInfo(req)
        t.resume()
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let ok = http.map { (200..<300).contains($0.statusCode) } ?? true
        guard dataTask === mainTask else {
            // 不是音频（服务器报错页之类）就别喂给播放器
            if !ok || http?.statusCode == 200 {
                if let req = rangeTasks.removeValue(forKey: dataTask.taskIdentifier), !req.isFinished, !req.isCancelled {
                    req.finishLoading(with: URLError(.badServerResponse))
                }
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
            return
        }
        // 第二段起必须是 206；返回 200 说明又从头给了，接上去会错位
        if !ok || (chunkStart > 0 && http?.statusCode != 206) {
            failed = URLError(.badServerResponse)
            completionHandler(.cancel)
            process()
            return
        }
        total = http.flatMap(Self.totalSize) ?? response.expectedContentLength
        let mime = (response.mimeType ?? "").lowercased()
        (uti, ext) = Self.type(mime: mime, ext: ext)
        completionHandler(.allow)
        process()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if let req = rangeTasks[dataTask.taskIdentifier] {
            req.dataRequest?.respond(with: data)
            return
        }
        guard dataTask === mainTask, let writer else { return }
        do {
            try writer.seekToEnd()
            try writer.write(contentsOf: data)
            downloaded += Int64(data.count)
            retries = 0
        } catch {
            failed = error
        }
        process()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let req = rangeTasks.removeValue(forKey: task.taskIdentifier) {
            if !req.isFinished && !req.isCancelled {
                if let error, (error as? URLError)?.code != .cancelled {
                    req.finishLoading(with: error)
                } else if error == nil, chunked, total > 0, let d = req.dataRequest {
                    let end = d.requestsAllDataToEndOfResource ? total : min(total, d.requestedOffset + Int64(d.requestedLength))
                    if d.currentOffset < end, task.countOfBytesReceived > 0 {
                        startRange(for: req, from: d.currentOffset)
                    } else {
                        req.finishLoading()
                    }
                } else {
                    req.finishLoading()
                }
            }
            return
        }
        guard task === mainTask, !cancelled else { return }
        let brokeOff = error != nil || (!chunked && total > 0 && downloaded < total)
        if brokeOff, failed == nil, downloaded > 0, retries < 5 {
            // 下到一半断了（切换网络、信号不好）：等一下从断的地方接着下，已下好的部分照常播放
            retries += 1
            queue.asyncAfter(deadline: .now() + Double(retries)) { [weak self] in
                guard let self, !self.cancelled else { return }
                self.startMain()
            }
            return
        }
        if brokeOff {
            if failed == nil { failed = error ?? URLError(.networkConnectionLost) }
            try? FileManager.default.removeItem(at: partURL)
        } else if failed == nil, chunked, total > 0, downloaded < total, downloaded > chunkStart {
            startMain()
            return
        } else if failed == nil, total <= 0 || downloaded >= total {
            finished = true
            try? writer?.close()
            writer = nil
            // 下完：改成正式文件名，之后同一首直接放本地。
            // 是改名不是复制：已打开的读句柄照样能用，也不会多占一份空间
            let final = AudioCache.dir.appendingPathComponent(AudioCache.name(key) + "." + ext)
            try? FileManager.default.removeItem(at: final)
            if (try? FileManager.default.moveItem(at: partURL, to: final)) != nil {
                AudioCache.trim(keeping: final)
            }
        }
        process()
    }

    /// 由 MIME 类型（取不到时看扩展名）得出系统认的类型标识和存盘扩展名。
    static func type(mime: String, ext: String) -> (String, String) {
        switch mime {
        case "audio/mpeg", "audio/mp3": return ("public.mp3", "mp3")
        case "audio/flac", "audio/x-flac": return ("org.xiph.flac", "flac")
        case "audio/mp4", "audio/x-m4a", "audio/m4a", "audio/aac": return ("com.apple.m4a-audio", "m4a")
        case "video/mp4": return ("public.mpeg-4", "mp4")
        default:
            switch ext {
            case "flac": return ("org.xiph.flac", "flac")
            case "m4a", "aac": return ("com.apple.m4a-audio", "m4a")
            case "mp4", "m4s": return ("public.mpeg-4", "mp4")
            default: return ("public.mp3", "mp3")
            }
        }
    }
}
