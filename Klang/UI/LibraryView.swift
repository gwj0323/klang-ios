import SwiftUI
import UniformTypeIdentifiers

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

/// 曲库：歌单（本地 + 各平台）、本地歌曲 / 歌手 / 专辑 / 文件夹。
/// 歌单和专辑是两列大封面，其余是列表。导入文件或文件夹，也可以在“文件”App 里把歌拖进 Klang 文件夹。
struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @State private var tab: LibraryTab = LibraryTab(rawValue: Settings.shared.libraryDefaultView) ?? .playlists
    @State private var sort: SortMode = .added
    @State private var importing = false
    @State private var importFolder = false
    @State private var creating = false
    @State private var newName = ""
    @State private var filter = ""

    private let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

    var body: some View {
        content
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
                        Button { creating = true } label: { Label("新建歌单", systemImage: "music.note.list") }
                        Section {
                            Button { importFolder = false; importing = true } label: { Label("导入音乐文件", systemImage: "doc.badge.plus") }
                            Button { importFolder = true; importing = true } label: { Label("导入文件夹", systemImage: "folder.badge.plus") }
                            Button { app.rescanLibrary() } label: { Label("重新扫描", systemImage: "arrow.clockwise") }
                        }
                    } label: { Image(systemName: "plus") }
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

    /// 歌曲页用 List（要左滑删除），其他页用滚动视图排封面。
    @ViewBuilder
    private var content: some View {
        if tab == .songs {
            List {
                Group {
                    tabs
                    if app.librarySongs.isEmpty { emptyLocal } else { songsContent }
                }
                .listRowInsets(EdgeInsets())
            }
            .listStyle(.plain)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    tabs
                    if tab == .playlists {
                        playlistsContent
                    } else if app.librarySongs.isEmpty {
                        emptyLocal
                    } else if tab == .albums {
                        albumsContent
                    } else {
                        groupsContent
                    }
                }
                .padding(.bottom, 24)
            }
        }
    }

    // MARK: 分类

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LibraryTab.allCases, id: \.self) { t in
                    Button { tab = t } label: {
                        Text(t.label)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(tab == t ? Color(.systemBackground) : Color.primary)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(tab == t ? Color.primary : Color(.secondarySystemFill), in: Capsule())
                    }
                    .buttonStyle(BouncyStyle())
                    .accessibilityAddTraits(tab == t ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .listRowSeparator(.hidden)
    }

    // MARK: 歌单

    private var keyword: String { filter.trimmingCharacters(in: .whitespaces) }

    private func matches(_ name: String) -> Bool { keyword.isEmpty || name.localizedCaseInsensitiveContains(keyword) }

    @ViewBuilder
    private var playlistsContent: some View {
        let local = app.playlists.playlists.filter { matches($0.name) }
        let cloud = app.cloudPlaylists.filter { matches($0.name) }
        if local.isEmpty && cloud.isEmpty {
            CenterMessage(title: keyword.isEmpty ? "还没有歌单" : "没有找到“\(keyword)”")
        }
        if !local.isEmpty {
            SectionTitle(title: "本地歌单")
            grid {
                ForEach(local) { p in
                    card(p.name, "\(p.songs.count) 首", cover: p.songs.first?.coverUrl, heart: p.isFavorites) { app.push(.localPlaylist(p.id)) }
                        .contextMenu { if !p.songs.isEmpty { playMenu(p.songs) } }
                }
            }
        }
        ForEach([SongSource.netease, .qq, .bili], id: \.self) { src in
            let list = cloud.filter { $0.source == src }
            if !list.isEmpty {
                SectionTitle(title: src.label)
                grid {
                    ForEach(list, id: \.self) { p in
                        card(p.name, "\(p.trackCount) 首", cover: p.coverUrl, heart: p.isLiked) { app.push(.playlist(p)) }
                    }
                }
            }
        }
    }

    private func grid<C: View>(@ViewBuilder _ cells: () -> C) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 18) { cells() }
            .padding(.horizontal, 16)
    }

    private func card(_ title: String, _ subtitle: String, cover: String?, heart: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                RemoteImage(url: cover, size: 180, cornerRadius: 12)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .bottomTrailing) {
                        if heart {
                            Image(systemName: "heart.fill").font(.footnote).foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(.black.opacity(0.35), in: Circle())
                                .padding(8)
                        }
                    }
                    .padding(.bottom, 4)
                Text(title).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .buttonStyle(BouncyStyle(scale: 0.97))
    }

    @ViewBuilder
    private func playMenu(_ songs: [Song]) -> some View {
        Button { app.play(songs, 0) } label: { Label("播放", systemImage: "play") }
        Button { app.player.shuffleAll(songs) } label: { Label("随机播放", systemImage: "shuffle") }
    }

    // MARK: 本地歌曲

    private var filtered: [Song] {
        let kw = keyword
        guard !kw.isEmpty else { return app.librarySongs }
        return app.librarySongs.filter {
            $0.title.localizedCaseInsensitiveContains(kw) || $0.artist.localizedCaseInsensitiveContains(kw) || $0.album.localizedCaseInsensitiveContains(kw)
        }
    }

    @ViewBuilder
    private var songsContent: some View {
        let list = sorted(filtered)
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button { app.play(list, 0) } label: { playLabel("播放", "play.fill") }
                Button { app.player.shuffleAll(list) } label: { playLabel("随机播放", "shuffle") }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(list.isEmpty)
            HStack {
                Text("\(list.count) 首").foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Picker("排序", selection: $sort) {
                        ForEach(SortMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                } label: {
                    HStack(spacing: 4) { Image(systemName: "arrow.up.arrow.down"); Text(sort.label) }
                }
            }
            .font(.subheadline)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .listRowSeparator(.hidden)
        ForEach(Array(list.enumerated()), id: \.element.key) { i, s in
            SongRow(song: s, showSource: false) { app.play(list, i) }
                .swipeActions {
                    Button(role: .destructive) { app.deleteFromLibrary(s) } label: { Label("删除", systemImage: "trash") }
                }
        }
    }

    /// 列表里的 Label 图标和文字隔得很开，这里自己排
    private func playLabel(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(title).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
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

    // MARK: 歌手 / 专辑 / 文件夹

    private struct SongGroup: Identifiable {
        var id: String
        var songs: [Song]
        var cover: String? { songs.first { $0.coverUrl != nil }?.coverUrl }
    }

    private func groups(_ songs: [Song]? = nil, _ by: (Song) -> String) -> [SongGroup] {
        Dictionary(grouping: songs ?? filtered, by: by)
            .map { SongGroup(id: $0.key, songs: $0.value) }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    private var albumsContent: some View {
        // B站视频没有专辑，那一栏填的是 UP 主，不放进来
        let list = groups(filtered.filter { !($0.source == .bili && $0.album == $0.artist) }) { $0.album.isBlank ? "未知专辑" : $0.album }
        return grid {
            ForEach(list) { g in
                let artist = g.songs.first?.artist ?? ""
                card(g.id, artist.isBlank ? "\(g.songs.count) 首" : artist, cover: g.cover) { app.push(.localGroup(g.id, g.songs)) }
                    .contextMenu { playMenu(g.songs) }
            }
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private var groupsContent: some View {
        let folders = tab == .folders
        let list = groups { s in
            guard folders else { return s.artist.isBlank ? "未知歌手" : s.artist }
            if !s.isLocal { return "已下载" }
            let d = ((s.localPath ?? "") as NSString).deletingLastPathComponent
            return d.isEmpty ? "Klang" : d
        }
        ForEach(list) { g in
            Button { app.push(.localGroup(g.id, g.songs)) } label: {
                HStack(spacing: 14) {
                    if folders {
                        Image(systemName: "folder").font(.title2).foregroundStyle(Color.accentColor).frame(width: 52, height: 52)
                    } else {
                        RemoteImage(url: g.cover, size: 52, cornerRadius: 26).frame(width: 52, height: 52)
                    }
                    Text(g.id).lineLimit(1)
                    Spacer()
                    Text("\(g.songs.count) 首").font(.subheadline).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle())
            .foregroundStyle(.primary)
            .contextMenu { playMenu(g.songs) }
            Divider().padding(.leading, 82)
        }
    }

    private var emptyLocal: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note.house").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("还没有本地音乐").font(.headline)
            Text("下载的歌曲会显示在这里。也可以点右上角的 + 导入，或在“文件”App 中把音乐放进 Klang 文件夹。")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("导入音乐") { importFolder = false; importing = true }.buttonStyle(.borderedProminent)
            if app.scanning { ProgressView() }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .padding(.vertical, 60)
        .listRowSeparator(.hidden)
    }
}
