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
                    Text("下载的歌曲会显示在这里。")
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
    @State private var confirmHistory = false

    var body: some View {
        @Bindable var s = app.settings
        Form {
            Section("下载") {
                Toggle("只在 Wi-Fi 下下载", isOn: $s.downloadWifiOnly)
                Toggle("始终下载无损", isOn: $s.downloadQualityLossless)
                NavRow(title: "下载管理", value: app.downloads.items.isEmpty ? nil : formatBytes(app.downloads.totalBytes)) { app.push(.downloads) }
            }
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
                Text("听过的歌曲会保存在本机，超出上限时自动删除最早的。")
            }
            Section {
                row("图片、歌词和列表", usage.images + usage.localArt + usage.lyrics + usage.lists, nil)
                Button("清除其他缓存", role: .destructive) {
                    ImageLoader.shared.clear()
                    try? FileManager.default.removeItem(at: AppDirs.support.appendingPathComponent("lyrics"))
                    Task { await app.listCache.clearAll(); measure() }
                    app.showToast("已清除缓存")
                }
            } header: { Text("其他缓存") }
            Section {
                row("本地音乐", usage.localMusic, "在“文件”App 中管理")
            }
            Section {
                Button("清除收听记录", role: .destructive) { confirmHistory = true }
                    .confirmationDialog("最近播放和听歌统计将被清空。", isPresented: $confirmHistory, titleVisibility: .visible) {
                        Button("清除收听记录", role: .destructive) {
                            Task {
                                await app.history.clear()
                                app.recent = []
                                app.showToast("已清除收听记录")
                            }
                        }
                    }
            }
        }
        .navigationTitle("下载与存储")
        .navigationBarTitleDisplayMode(.inline)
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
