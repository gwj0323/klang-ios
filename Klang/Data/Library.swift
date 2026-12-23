import Foundation
import AVFoundation
import Observation
import UIKit
import CryptoKit

// MARK: - 本地音乐

/// 本地音乐库：扫描“文稿”目录（“文件”App 里的“我的 iPhone › Klang”）下的音频文件，
/// 读出标签和内嵌封面。索引缓存在 library.json，文件没变就不重读。对应安卓版 LocalLibrary。
actor LocalLibrary {
    static let audioExts: Set<String> = ["mp3", "m4a", "m4b", "aac", "flac", "wav", "aif", "aiff", "caf", "alac", "mp4", "opus"]

    private struct Entry: Codable {
        var size: Int64
        var mtime: Double
        var song: Song
        var addedAt: Double
    }

    private let indexFile = AppDirs.support.appendingPathComponent("library.json")
    private var entries: [String: Entry] = [:]
    private var loaded = false

    private func loadIndex() {
        guard !loaded else { return }
        loaded = true
        if let d = try? Data(contentsOf: indexFile), let e = try? JSONDecoder().decode([String: Entry].self, from: d) { entries = e }
    }

    /// 已索引的歌（不扫描磁盘，启动时先用这个）。
    func cached() -> [Song] {
        loadIndex()
        return sorted(entries)
    }

    private func sorted(_ e: [String: Entry]) -> [Song] {
        e.values.sorted { $0.addedAt > $1.addedAt }.map(\.song)
    }

    func addedAt(_ key: String) -> Double { entries[key.replacingOccurrences(of: "local:", with: "")]?.addedAt ?? 0 }

    /// 扫描文稿目录：新文件读标签，删掉的文件移出索引。
    func scan() async -> [Song] {
        loadIndex()
        var seen: [String: Entry] = [:]
        for (url, rel, size, mtime) in Self.listAudioFiles() {
            // 封面存在系统可能清理的缓存目录里，没了就重读一次
            if let old = entries[rel], old.size == size, old.mtime == mtime, Self.coverExists(old.song) {
                seen[rel] = old
                continue
            }
            let song = await Self.readSong(url, rel: rel)
            seen[rel] = Entry(size: size, mtime: mtime, song: song, addedAt: entries[rel]?.addedAt ?? Date().timeIntervalSince1970)
        }
        entries = seen
        if let d = try? JSONEncoder().encode(seen) { try? d.write(to: indexFile, options: .atomic) }
        return sorted(seen)
    }

    private nonisolated static func coverExists(_ s: Song) -> Bool {
        guard let c = s.coverUrl, c.hasPrefix("localart:") else { return true }
        return FileManager.default.fileExists(atPath: AppDirs.localArt.appendingPathComponent(String(c.dropFirst("localart:".count))).path)
    }

    /// 文稿目录下的音频文件：(地址, 相对路径, 大小, 修改时间)。
    private nonisolated static func listAudioFiles() -> [(URL, String, Int64, Double)] {
        let root = AppDirs.documents
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        let rootPath = root.standardizedFileURL.path
        var files: [(URL, String, Int64, Double)] = []
        while let url = en.nextObject() as? URL {
            guard audioExts.contains(url.pathExtension.lowercased()),
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            var rel = url.standardizedFileURL.path
            if rel.hasPrefix(rootPath) { rel = String(rel.dropFirst(rootPath.count)) }
            rel = rel.trimChars("/")
            files.append((url, rel, Int64(v.fileSize ?? 0), v.contentModificationDate?.timeIntervalSince1970 ?? 0))
        }
        return files
    }

    /// 读标签：标题 / 歌手 / 专辑 / 时长 / 内嵌封面。没有标签时用文件名（“歌手 - 歌名”也认）。
    static func readSong(_ url: URL, rel: String) async -> Song {
        let asset = AVURLAsset(url: url)
        var title = "", artist = "", album = ""
        var art: Data?
        let meta = (try? await asset.load(.commonMetadata)) ?? []
        for item in meta {
            guard let key = item.commonKey else { continue }
            switch key {
            case .commonKeyTitle: title = (try? await item.load(.stringValue)) ?? title
            case .commonKeyArtist: artist = (try? await item.load(.stringValue)) ?? artist
            case .commonKeyAlbumName: album = (try? await item.load(.stringValue)) ?? album
            case .commonKeyArtwork: art = (try? await item.load(.dataValue)) ?? art
            default: break
            }
        }
        let dur = (try? await asset.load(.duration)).map { $0.isNumeric ? Int64($0.seconds * 1000) : 0 } ?? 0
        let base = url.deletingPathExtension().lastPathComponent
        if title.isBlank {
            let parts = base.components(separatedBy: " - ")
            if parts.count >= 2 && artist.isBlank {
                artist = parts[0].trimmingCharacters(in: .whitespaces)
                title = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            } else {
                title = base
            }
        }
        var cover: String?
        if let art, let img = UIImage(data: art), let jpg = img.jpegData(compressionQuality: 0.85) {
            let name = Insecure.SHA1.hash(data: Data(rel.utf8)).map { String(format: "%02x", $0) }.joined() + ".jpg"
            try? jpg.write(to: AppDirs.localArt.appendingPathComponent(name))
            cover = "localart:" + name
        }
        return Song(source: .local, id: rel, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                    artist: artist.trimmingCharacters(in: .whitespacesAndNewlines), album: album.trimmingCharacters(in: .whitespacesAndNewlines),
                    durationMs: dur, coverUrl: cover, localPath: rel)
    }

    /// 把选中的文件（或整个文件夹）复制进文稿目录。返回复制的音频文件数。
    nonisolated static func importItems(_ urls: [URL]) -> Int {
        let fm = FileManager.default
        var n = 0
        for src in urls {
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: src.path, isDirectory: &isDir) else { continue }
            let dest = uniqueURL(AppDirs.documents.appendingPathComponent(src.lastPathComponent))
            if isDir.boolValue {
                // 文件夹：只复制里面的音频和 .lrc，保留目录结构
                guard let en = fm.enumerator(at: src, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                for case let f as URL in en {
                    let ext = f.pathExtension.lowercased()
                    guard audioExts.contains(ext) || ext == "lrc" else { continue }
                    let rel = f.path.replacingOccurrences(of: src.path, with: "").trimChars("/")
                    let target = dest.appendingPathComponent(rel)
                    try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if (try? fm.copyItem(at: f, to: target)) != nil, ext != "lrc" { n += 1 }
                }
            } else if (try? fm.copyItem(at: src, to: dest)) != nil, audioExts.contains(src.pathExtension.lowercased()) {
                n += 1
            }
        }
        return n
    }

    nonisolated static func uniqueURL(_ u: URL) -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: u.path) { return u }
        let base = u.deletingPathExtension().lastPathComponent
        let ext = u.pathExtension
        for i in 2...999 {
            let c = u.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? "\(base) (\(i))" : "\(base) (\(i)).\(ext)")
            if !fm.fileExists(atPath: c.path) { return c }
        }
        return u
    }

    func delete(_ song: Song) {
        guard let p = song.localPath else { return }
        try? FileManager.default.removeItem(at: AppDirs.documents.appendingPathComponent(p))
        entries.removeValue(forKey: p)
        if let d = try? JSONEncoder().encode(entries) { try? d.write(to: indexFile, options: .atomic) }
    }

    /// 和音频同名的 .lrc（自动识别 UTF-8 / GB18030）。
    nonisolated static func sidecarLyrics(_ song: Song) -> String? {
        guard let p = song.localPath else { return nil }
        let url = AppDirs.documents.appendingPathComponent(p).deletingPathExtension().appendingPathExtension("lrc")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decodeText(data)
    }

    nonisolated static func decodeText(_ data: Data) -> String {
        var d = data
        if d.starts(with: [0xEF, 0xBB, 0xBF]) { d = d.dropFirst(3) }
        if let s = String(data: d, encoding: .utf8) { return s }
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: d, encoding: gb) ?? String(decoding: d, as: UTF8.self)
    }
}

// MARK: - 本地歌单与收藏

struct LocalPlaylist: Codable, Hashable, Identifiable {
    static let favoritesId = "favorites"
    var id: String
    var name: String
    var songs: [Song]
    var createdAt: Double

    var isFavorites: Bool { id == Self.favoritesId }
}

/// 本地歌单（可以混放本地和云端歌曲）。“我的收藏”是一个固定歌单。对应安卓版 PlaylistStore。
@MainActor
@Observable
final class PlaylistStore {
    private(set) var playlists: [LocalPlaylist] = []
    private(set) var favoriteKeys: Set<String> = []
    @ObservationIgnored private let file = AppDirs.support.appendingPathComponent("playlists.json")

    init() {
        var list = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([LocalPlaylist].self, from: $0) } ?? []
        if !list.contains(where: \.isFavorites) {
            list.insert(LocalPlaylist(id: LocalPlaylist.favoritesId, name: "我的收藏", songs: [], createdAt: 0), at: 0)
        }
        publish(list, save: false)
    }

    var favorites: LocalPlaylist? { playlists.first(where: \.isFavorites) }

    @discardableResult
    func create(_ name: String) -> String {
        let id = UUID().uuidString
        let n = name.trimmingCharacters(in: .whitespaces)
        publish(playlists + [LocalPlaylist(id: id, name: n.isEmpty ? "新建歌单" : n, songs: [], createdAt: Date().timeIntervalSince1970)])
        return id
    }

    func rename(_ id: String, _ name: String) {
        guard !name.isBlank else { return }
        publish(playlists.map { var p = $0; if p.id == id { p.name = name.trimmingCharacters(in: .whitespaces) }; return p })
    }

    func delete(_ id: String) {
        guard id != LocalPlaylist.favoritesId else { return }
        publish(playlists.filter { $0.id != id })
    }

    /// 加歌（已在歌单里的跳过）。返回实际加入的数量。
    @discardableResult
    func add(_ id: String, _ songs: [Song]) -> Int {
        var added = 0
        publish(playlists.map { p in
            guard p.id == id else { return p }
            var have = Set(p.songs.map(\.key))
            let fresh = songs.filter { have.insert($0.key).inserted }
            added = fresh.count
            var q = p
            q.songs += fresh
            return q
        })
        return added
    }

    func remove(_ id: String, key: String) {
        publish(playlists.map { var p = $0; if p.id == id { p.songs.removeAll { $0.key == key } }; return p })
    }

    func move(_ id: String, from: IndexSet, to: Int) {
        publish(playlists.map { var p = $0; if p.id == id { p.songs.move(fromOffsets: from, toOffset: to) }; return p })
    }

    func isFavorite(_ s: Song) -> Bool { favoriteKeys.contains(s.key) }

    @discardableResult
    func toggleFavorite(_ s: Song) -> Bool {
        let fav = isFavorite(s)
        if fav { remove(LocalPlaylist.favoritesId, key: s.key) } else { add(LocalPlaylist.favoritesId, [s]) }
        return !fav
    }

    private func publish(_ list: [LocalPlaylist], save: Bool = true) {
        playlists = list
        favoriteKeys = Set(list.first(where: \.isFavorites)?.songs.map(\.key) ?? [])
        guard save else { return }
        let f = file
        Task.detached(priority: .utility) {
            if let d = try? JSONEncoder().encode(list) { try? d.write(to: f, options: .atomic) }
        }
    }
}

// MARK: - 离线下载

struct DownloadedSong: Codable, Hashable {
    var song: Song
    /// 相对 downloads 目录的文件名
    var file: String
    var sizeBytes: Int64
    var quality: String
    var atMs: Int64

    var url: URL { AppDirs.downloads.appendingPathComponent(file) }
}

enum DownloadState: Equatable {
    case queued
    case running(Double)
    case failed(String)
}

/// 离线下载：把云端歌曲按首选音质完整下载到应用私有目录，歌词顺带缓存。
/// 播放时优先用本地文件，没网也能听。逐首排队下载。对应安卓版 DownloadStore。
@MainActor
@Observable
final class DownloadStore {
    private(set) var items: [DownloadedSong] = []
    private(set) var tasks: [String: DownloadState] = [:]
    private(set) var keys: Set<String> = []
    @ObservationIgnored private var pending: [String: Song] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// 正在下的那首，取消时能真的停下传输
    @ObservationIgnored private var active: (key: String, task: Task<Void, Never>)?
    @ObservationIgnored private let index = AppDirs.support.appendingPathComponent("downloads.json")
    /// 由 AppModel 注入：取下载地址
    @ObservationIgnored var resolver: ((Song) async throws -> (URL, [String: String], String))?
    @ObservationIgnored var onFinished: ((Song) -> Void)?

    init() {
        let list = (try? Data(contentsOf: index)).flatMap { try? JSONDecoder().decode([DownloadedSong].self, from: $0) } ?? []
        publish(list.filter { FileManager.default.fileExists(atPath: $0.url.path) }, save: false)
        // 能重新下载的东西不占 iCloud 备份
        var dir = AppDirs.downloads
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? dir.setResourceValues(v)
    }

    func songOf(_ key: String) -> Song? { pending[key] }

    var queuedKeys: [String] { order.filter { tasks[$0] != nil } }

    /// 已下载的本地文件；没有则 nil。
    func fileFor(_ key: String) -> URL? {
        guard let i = items.first(where: { $0.song.key == key }) else { return nil }
        return FileManager.default.fileExists(atPath: i.url.path) ? i.url : nil
    }

    /// 加入下载队列：只收云端、没下过、也没在队列里的歌。返回加入的数量。
    @discardableResult
    func enqueue(_ songs: [Song]) -> Int {
        var n = 0
        for s in songs where !s.isLocal && !s.unavailable && !keys.contains(s.key) {
            if let st = tasks[s.key], case .failed = st {} else if tasks[s.key] != nil { continue }
            tasks[s.key] = .queued
            pending[s.key] = s
            if !order.contains(s.key) { order.append(s.key) }
            n += 1
        }
        startWorker()
        return n
    }

    func retryFailed() {
        let failed = tasks.filter { if case .failed = $0.value { return true }; return false }.map(\.key)
        for k in failed { tasks[k] = .queued }
        startWorker()
    }

    func cancel(_ key: String) {
        tasks.removeValue(forKey: key)
        pending.removeValue(forKey: key)
        order.removeAll { $0 == key }
        if active?.key == key { active?.task.cancel() }
    }

    func cancelAll() {
        active?.task.cancel()
        tasks = [:]
        pending = [:]
        order = []
    }

    func delete(_ key: String) {
        guard let item = items.first(where: { $0.song.key == key }) else { return }
        try? FileManager.default.removeItem(at: item.url)
        publish(items.filter { $0.song.key != key })
    }

    func deleteAll() {
        for i in items { try? FileManager.default.removeItem(at: i.url) }
        publish([])
    }

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }

    private func startWorker() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, let key = self.order.first(where: { self.tasks[$0] == .queued }), let song = self.pending[key] {
                let t = Task { await self.download(song) }
                self.active = (key, t)
                await t.value
                self.active = nil
            }
            self?.worker = nil
        }
    }

    private func download(_ song: Song) async {
        tasks[song.key] = .running(0)
        do {
            guard let resolver else { throw HTTPError.message("下载不可用") }
            let (url, headers, quality) = try await resolver(song)
            var ext = url.pathExtension.lowercased()
            if ext == "m4s" { ext = "m4a" }
            if !(2...4).contains(ext.count) { ext = "mp3" }
            let base = ((song.artist.isEmpty ? "未知歌手" : song.artist) + " - " + song.title)
                .replacingOccurrences(of: #"[\\/:*?"<>|]"#, with: "_", options: .regularExpression)
            let name = String(base.prefix(80)) + " [\(song.source.rawValue)-\(song.id)].\(ext)"
            let target = AppDirs.downloads.appendingPathComponent(name)
            var req = URLRequest(url: url)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let key = song.key
            let tmp = try await FileDownloader.download(req, wifiOnly: Settings.shared.downloadWifiOnly) { [weak self] p in
                Task { @MainActor in
                    guard let self, self.tasks[key] != nil else { return }
                    self.tasks[key] = .running(p)
                }
            }
            guard tasks[key] != nil else { try? FileManager.default.removeItem(at: tmp); return }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: tmp, to: target)
            let size = ((try? FileManager.default.attributesOfItem(atPath: target.path))?[.size] as? NSNumber)?.int64Value ?? 0
            let item = DownloadedSong(song: song, file: name, sizeBytes: size, quality: quality, atMs: Int64(Date().timeIntervalSince1970 * 1000))
            publish(items.filter { $0.song.key != key } + [item])
            tasks.removeValue(forKey: key)
            pending.removeValue(forKey: key)
            order.removeAll { $0 == key }
            onFinished?(song)
        } catch {
            // 取消后可能又重新加进了队列，别把它标成失败
            if Task.isCancelled { return }
            if tasks[song.key] != nil { tasks[song.key] = .failed(error.localizedDescription) }
        }
    }

    private func publish(_ list: [DownloadedSong], save: Bool = true) {
        items = list
        keys = Set(list.map(\.song.key))
        guard save else { return }
        let f = index
        Task.detached(priority: .utility) {
            if let d = try? JSONEncoder().encode(list) { try? d.write(to: f, options: .atomic) }
        }
    }
}

/// 带进度的下载：URLSessionDownloadTask + 代理。返回一个归调用方所有的临时文件。
final class FileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var cont: CheckedContinuation<URL, Error>?
    private var early: Error?
    private let lock = NSLock()
    private let progress: @Sendable (Double) -> Void
    private var lastReport = Date.distantPast
    private var status = 200

    private init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

    static func download(_ req: URLRequest, wifiOnly: Bool, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let d = FileDownloader(progress: progress)
        let cfg = URLSessionConfiguration.default
        cfg.allowsCellularAccess = !wifiOnly
        cfg.timeoutIntervalForRequest = 30
        if let u = req.url, NetGuard.isBili(u.absoluteString) { return try await chunked(req, cfg, progress) }
        let session = URLSession(configuration: cfg, delegate: d, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: req)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                d.wait(c)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func wait(_ c: CheckedContinuation<URL, Error>) {
        let e: Error? = lock.withLock {
            if early == nil { cont = c }
            return early
        }
        if let e { c.resume(throwing: e) }
    }

    /// 结果只交一次；还没人等就先记着（刚建好就被取消时会这样）。
    private func settle(_ r: Result<URL, Error>) {
        let c: CheckedContinuation<URL, Error>? = lock.withLock {
            defer { cont = nil }
            if cont == nil, case .failure(let e) = r { early = e }
            return cont
        }
        c?.resume(with: r)
    }

    /// B 站的服务器不收整首请求，一段一段取（和 CachingLoader 一样）。
    private static func chunked(_ base: URLRequest, _ cfg: URLSessionConfiguration, _ progress: @Sendable (Double) -> Void) async throws -> URL {
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let out = try FileHandle(forWritingTo: tmp)
        defer { try? out.close() }
        do {
            var done: Int64 = 0
            var total = Int64.max
            while done < total {
                try Task.checkCancellation()
                var r = base
                r.setValue("bytes=\(done)-\(done + CachingLoader.chunkSize - 1)", forHTTPHeaderField: "Range")
                let (data, rsp) = try await session.data(for: r)
                let code = (rsp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 206 || (code == 200 && done == 0), !data.isEmpty else { throw HTTPError.message("服务器返回 \(code)") }
                try out.write(contentsOf: data)
                done += Int64(data.count)
                guard code == 206 else { break }
                guard let h = rsp as? HTTPURLResponse, let t = CachingLoader.totalSize(h) else { throw HTTPError.message("服务器没有给出文件大小") }
                total = t
                progress(Double(done) / Double(total))
            }
            return tmp
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0, Date().timeIntervalSince(lastReport) > 0.3 else { return }
        lastReport = Date()
        progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { return }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: tmp)
            settle(.success(tmp))
        } catch {
            settle(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        settle(.failure(error ?? HTTPError.message("服务器返回 \(status)")))
    }
}

// MARK: - 存储占用

struct StorageUsage {
    var images: Int64 = 0
    var lyrics: Int64 = 0
    var lists: Int64 = 0
    var downloads: Int64 = 0
    var localMusic: Int64 = 0
    var localArt: Int64 = 0
    var audio: Int64 = 0

    static func measure() -> StorageUsage {
        StorageUsage(
            images: size(AppDirs.caches.appendingPathComponent("image_cache")),
            lyrics: size(AppDirs.support.appendingPathComponent("lyrics")),
            lists: size(AppDirs.support.appendingPathComponent("cloud_lists")),
            downloads: size(AppDirs.downloads),
            localMusic: size(AppDirs.documents),
            localArt: size(AppDirs.localArt),
            audio: size(AudioCache.dir)
        )
    }

    static func size(_ dir: URL) -> Int64 {
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in en {
            let v = try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }
}

func formatBytes(_ b: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
}
