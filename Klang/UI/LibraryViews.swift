import SwiftUI
import UniformTypeIdentifiers

// MARK: - 加入歌单

struct AddToPlaylistSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var songs: [Song]
    @State private var newName = ""
    @State private var creating = false

    @MainActor static func present(_ app: AppModel, _ songs: [Song]) {
        guard !songs.isEmpty else { return }
        app.addToPlaylistSongs = songs
    }

    var body: some View {
        NavigationStack {
            List {
                Button { creating = true } label: { Label("新建歌单", systemImage: "plus.circle.fill") }
                ForEach(app.playlists.playlists) { p in
                    Button {
                        let n = app.playlists.add(p.id, songs)
                        app.showToast(n > 0 ? "已加入「\(p.name)」" : "歌单里已经有了")
                        app.addToPlaylistSongs = nil
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            PlaylistCover(p: p, size: 44)
                            VStack(alignment: .leading) {
                                Text(p.name).foregroundStyle(.primary)
                                Text("\(p.songs.count) 首").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(songs.count > 1 ? "加入歌单（\(songs.count) 首）" : "加入歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { app.addToPlaylistSongs = nil; dismiss() } } }
            .alert("新建歌单", isPresented: $creating) {
                TextField("歌单名称", text: $newName)
                Button("取消", role: .cancel) { newName = "" }
                Button("创建") {
                    let id = app.playlists.create(newName)
                    app.playlists.add(id, songs)
                    app.showToast("已加入新歌单")
                    newName = ""
                    app.addToPlaylistSongs = nil
                    dismiss()
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 本地歌单封面：第一首歌的封面，“我的收藏”用心形。
struct PlaylistCover: View {
    var p: LocalPlaylist
    var size: CGFloat

    var body: some View {
        ZStack {
            Artwork(song: p.songs.first, size: size, cornerRadius: size * 0.2).frame(width: size, height: size)
            if p.isFavorites {
                Image(systemName: "heart.fill").foregroundStyle(.white).shadow(radius: 3)
            }
        }
    }
}

// MARK: - 本地歌单页

struct LocalPlaylistView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var id: String
    @State private var renaming = false
    @State private var name = ""
    @State private var confirmDelete = false

    var body: some View {
        let p = app.playlists.playlists.first { $0.id == id }
        SongCollectionView(
            title: p?.name ?? "歌单",
            subtitle: "本地歌单 · \(p?.songs.count ?? 0) 首",
            coverUrl: p?.songs.first?.coverUrl,
            songs: .done(p?.songs ?? []),
            onRemove: { s in app.playlists.remove(id, key: s.key) },
            extraMenu: p?.isFavorites == false ? AnyView(Group {
                Button { name = p?.name ?? ""; renaming = true } label: { Label("重命名", systemImage: "pencil") }
                Button(role: .destructive) { confirmDelete = true } label: { Label("删除歌单", systemImage: "trash") }
            }) : nil
        )
        .alert("重命名歌单", isPresented: $renaming) {
            TextField("歌单名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("确定") { app.playlists.rename(id, name) }
        }
        .confirmationDialog("删除这个歌单？歌曲本身不会被删除。", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                app.playlists.delete(id)
                dismiss()
            }
        }
    }
}

// MARK: - 曲库

enum LibraryTab: String, CaseIterable {
    case playlists, songs, artists, albums, folders
    var label: String {
        switch self {
        case .playlists: return "歌单"
        case .songs: return "歌曲"
        case .artists: return "歌手"
        case .albums: return "专辑"
        case .folders: return "文件夹"
        }
    }
}

enum SortMode: String, CaseIterable {
    case added, title, artist, album, duration
    var label: String {
        switch self {
        case .added: return "添加时间"
        case .title: return "标题"
        case .artist: return "歌手"
        case .album: return "专辑"
        case .duration: return "时长"
        }
    }
}

/// 曲库：歌单（本地 + 云端）、本地歌曲 / 歌手 / 专辑 / 文件夹。导入文件或文件夹，也可以在“文件”App 里把歌拖进 Klang 文件夹。
struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @State private var tab: LibraryTab = LibraryTab(rawValue: Settings.shared.libraryDefaultView) ?? .playlists
    @State private var sort: SortMode = .added
    @State private var importing = false
    @State private var importFolder = false
    @State private var creating = false
    @State private var newName = ""
    @State private var filter = ""

    var body: some View {
        List {
            Picker("视图", selection: $tab) {
                ForEach(LibraryTab.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))

            switch tab {
            case .playlists: playlistsSection
            case .songs: songsSection
            case .artists: groupSection(groupBy: { $0.artist.isBlank ? "未知歌手" : $0.artist }, icon: "person.crop.circle")
            case .albums: groupSection(groupBy: { $0.album.isBlank ? "未知专辑" : $0.album }, icon: "square.stack")
            case .folders: groupSection(groupBy: { s in
                let p = (s.localPath ?? "") as NSString
                let d = p.deletingLastPathComponent
                return d.isEmpty ? "Klang" : d
            }, icon: "folder")
            }
        }
        .listStyle(.plain)
        .navigationTitle("曲库")
        .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "在曲库中查找")
        .refreshable { app.rescanLibrary() }
        .onChange(of: tab) { _, t in app.settings.libraryDefaultView = t.rawValue }
        .onChange(of: app.settings.libraryDefaultView) { _, v in
            if let t = LibraryTab(rawValue: v), t != tab { tab = t }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { importFolder = false; importing = true } label: { Label("导入音乐文件", systemImage: "doc.badge.plus") }
                    Button { importFolder = true; importing = true } label: { Label("导入文件夹", systemImage: "folder.badge.plus") }
                    Button { creating = true } label: { Label("新建歌单", systemImage: "music.note.list") }
                    Button { app.rescanLibrary() } label: { Label("重新扫描", systemImage: "arrow.clockwise") }
                    if tab == .songs {
                        Picker("排序", selection: $sort) {
                            ForEach(SortMode.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                    }
                } label: { Image(systemName: "plus.circle") }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: importFolder ? [.folder] : [.audio], allowsMultipleSelection: !importFolder) { r in
            if case .success(let urls) = r { app.importFiles(urls) }
        }
        .alert("新建歌单", isPresented: $creating) {
            TextField("歌单名称", text: $newName)
            Button("取消", role: .cancel) { newName = "" }
            Button("创建") {
                let id = app.playlists.create(newName)
                newName = ""
                app.push(.localPlaylist(id))
            }
        }
    }

    private var filtered: [Song] {
        let kw = filter.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return app.localSongs }
        return app.localSongs.filter {
            $0.title.localizedCaseInsensitiveContains(kw) || $0.artist.localizedCaseInsensitiveContains(kw) || $0.album.localizedCaseInsensitiveContains(kw)
        }
    }

    @ViewBuilder
    private var playlistsSection: some View {
        Section("本地歌单") {
            ForEach(app.playlists.playlists) { p in
                Button { app.push(.localPlaylist(p.id)) } label: {
                    HStack(spacing: 12) {
                        PlaylistCover(p: p, size: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).foregroundStyle(.primary)
                            Text("\(p.songs.count) 首").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        let cloud = app.cloudPlaylists
        if !cloud.isEmpty {
            Section("云端歌单") {
                ForEach(cloud, id: \.self) { p in
                    Button { app.push(.playlist(p)) } label: { PlaylistRow(p: p).padding(.horizontal, -16) }
                }
            }
        }
    }

    @ViewBuilder
    private var songsSection: some View {
        let list = sorted(filtered)
        if app.localSongs.isEmpty {
            emptyLocal
        } else {
            Section {
                ForEach(Array(list.enumerated()), id: \.element.key) { i, s in
                    SongRow(song: s, showSource: false) { app.play(list, i) }
                        .listRowInsets(EdgeInsets())
                        .swipeActions {
                            Button(role: .destructive) { app.deleteLocal(s) } label: { Label("删除", systemImage: "trash") }
                        }
                }
            } header: {
                HStack {
                    Text("\(list.count) 首")
                    Spacer()
                    Button { app.player.shuffleAll(list) } label: { Label("随机播放", systemImage: "shuffle") }.font(.caption)
                }
            }
        }
    }

    private func sorted(_ list: [Song]) -> [Song] {
        switch sort {
        case .added: return list
        case .title: return list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist: return list.sorted { $0.artist.localizedStandardCompare($1.artist) == .orderedAscending }
        case .album: return list.sorted { $0.album.localizedStandardCompare($1.album) == .orderedAscending }
        case .duration: return list.sorted { $0.durationMs > $1.durationMs }
        }
    }

    @ViewBuilder
    private func groupSection(groupBy: @escaping (Song) -> String, icon: String) -> some View {
        if app.localSongs.isEmpty {
            emptyLocal
        } else {
            let groups = Dictionary(grouping: filtered, by: groupBy).sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            ForEach(groups, id: \.key) { name, songs in
                Button { app.push(.localGroup(name, songs)) } label: {
                    HStack(spacing: 12) {
                        if icon == "folder" {
                            Image(systemName: icon).font(.title2).foregroundStyle(Color.accentColor).frame(width: 48, height: 48)
                        } else {
                            Artwork(song: songs.first(where: { $0.coverUrl != nil }) ?? songs.first, size: 48, cornerRadius: icon == "person.crop.circle" ? 24 : 8)
                                .frame(width: 48, height: 48)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).foregroundStyle(.primary).lineLimit(1)
                            Text("\(songs.count) 首").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var emptyLocal: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note.house").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("还没有本地音乐").font(.headline)
            Text("点右上角的 + 导入音乐文件或文件夹；也可以打开“文件”App，把歌放进“我的 iPhone › Klang”，再下拉刷新。")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("导入音乐") { importFolder = false; importing = true }.buttonStyle(.borderedProminent)
            if app.scanning { ProgressView() }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .listRowSeparator(.hidden)
    }
}

// MARK: - 下载管理

struct DownloadsView: View {
    @Environment(AppModel.self) private var app
    @State private var confirmClear = false

    var body: some View {
        let d = app.downloads
        let songs = d.items.sorted { $0.atMs > $1.atMs }.map(\.song)
        List {
            let queued = d.queuedKeys
            if !queued.isEmpty {
                Section {
                    ForEach(queued, id: \.self) { key in
                        if let s = d.songOf(key) {
                            HStack(spacing: 12) {
                                Artwork(song: s, size: 40, cornerRadius: 6).frame(width: 40, height: 40)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(s.title).lineLimit(1)
                                    switch d.tasks[key] {
                                    case .running(let p): ProgressView(value: p)
                                    case .failed(let m): Text(m).font(.caption).foregroundStyle(.red).lineLimit(2)
                                    default: Text("等待中").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Button { d.cancel(key) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("正在下载")
                        Spacer()
                        Button("重试失败") { d.retryFailed() }.font(.caption)
                        Button("全部取消") { d.cancelAll() }.font(.caption)
                    }
                }
            }
            Section {
                if songs.isEmpty {
                    Text("还没有下载。在歌曲的菜单里选“下载”，或在歌单右上角选“全部下载”。")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(songs.enumerated()), id: \.element.key) { i, s in
                        SongRow(song: s) { app.play(songs, i) }
                            .listRowInsets(EdgeInsets())
                            .swipeActions {
                                Button(role: .destructive) { d.delete(s.key) } label: { Label("删除", systemImage: "trash") }
                            }
                    }
                }
            } header: {
                Text("已下载 \(songs.count) 首 · \(formatBytes(d.totalBytes))")
            }
        }
        .listStyle(.plain)
        .navigationTitle("下载管理")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { app.play(songs, 0) } label: { Label("全部播放", systemImage: "play.fill") }
                    Button(role: .destructive) { confirmClear = true } label: { Label("删除全部下载", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
                .disabled(songs.isEmpty)
            }
        }
        .confirmationDialog("删除全部已下载的歌曲？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("删除全部", role: .destructive) { d.deleteAll() }
        }
    }
}

// MARK: - 存储空间

struct StorageView: View {
    @Environment(AppModel.self) private var app
    @State private var usage = StorageUsage()
    @State private var loaded = false
    var body: some View {
        Form {
            Section {
                row("本地音乐", usage.localMusic, "文稿目录里的音乐，在“文件”App 中管理")
                row("离线下载", usage.downloads, nil)
            } header: { Text("音乐") }
            Section {
                Picker("缓存上限", selection: Binding(get: { app.settings.cacheLimitMb }, set: { app.settings.cacheLimitMb = $0 })) {
                    Text("不缓存").tag(0)
                    Text("512 MB").tag(512)
                    Text("1 GB").tag(1024)
                    Text("2 GB").tag(2048)
                    Text("4 GB").tag(4096)
                    Text("8 GB").tag(8192)
                }
                .onChange(of: app.settings.cacheLimitMb) { _, v in
                    if v == 0 { AudioCache.clear() } else { AudioCache.trim() }
                    measure()
                }
                row("已缓存", usage.audio, nil)
                Button("清除音频缓存", role: .destructive) {
                    AudioCache.clear()
                    app.showToast("已清除音频缓存")
                    measure()
                }
            } header: { Text("在线音频缓存") } footer: {
                Text("在线歌曲边播边存，完整听过一次后再放就不用联网。超过上限时先删最久没听的。下载的歌不算在里面。")
            }
            Section {
                row("图片缓存", usage.images + usage.localArt, nil)
                Button("清除图片缓存") {
                    ImageLoader.shared.clear()
                    app.showToast("已清除图片缓存")
                    measure()
                }
                row("歌词缓存", usage.lyrics, nil)
                Button("清除歌词缓存") {
                    try? FileManager.default.removeItem(at: AppDirs.support.appendingPathComponent("lyrics"))
                    app.showToast("已清除歌词缓存")
                    measure()
                }
                row("列表缓存", usage.lists, "首页和歌单的离线副本")
                Button("清除列表缓存") {
                    Task { await app.listCache.clearAll(); measure() }
                    app.showToast("已清除列表缓存")
                }
            } header: { Text("其他缓存") }
        }
        .navigationTitle("存储空间")
        .overlay { if !loaded { ProgressView() } }
        .task { measure() }
    }

    private func row(_ title: String, _ bytes: Int64, _ note: String?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(loaded ? formatBytes(bytes) : "…").foregroundStyle(.secondary)
        }
    }

    private func measure() {
        Task {
            usage = await Task.detached { StorageUsage.measure() }.value
            loaded = true
        }
    }
}
