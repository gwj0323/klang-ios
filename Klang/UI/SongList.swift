import SwiftUI

/// 应用内导航目标。
enum Route: Hashable {
    case playlist(CloudPlaylist)
    case artist(SongSource, String, String)
    case album(SongSource, String, String)
    case songs(String, [Song])
    case login(SongSource)
    case recent
    case settings
    case settingsPage(SettingsPage)
    case localPlaylist(String)
    case localGroup(String, [Song])
    case downloads
    case effects
    case stats
    case quality(Song)
    case storage
}

/// 一首歌的操作菜单（长按或点“更多”）。
struct SongMenuItems: View {
    @Environment(AppModel.self) private var app
    var song: Song
    var onRemove: (() -> Void)? = nil

    var body: some View {
        if !song.unavailable || app.settings.autoSwitchSource {
            Button { app.player.playNext(song); app.showToast("将在下一首播放") } label: { Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button { app.player.addToQueue([song]); app.showToast("已加入播放队列") } label: { Label("加入播放队列", systemImage: "text.badge.plus") }
        }
        let liked = app.isLiked(song)
        Button { app.toggleLike(song) } label: {
            Label(liked ? (song.source == .netease && app.neteaseAccount != nil ? "取消喜欢" : "取消收藏") : (song.source == .netease && app.neteaseAccount != nil ? "喜欢" : "收藏"),
                  systemImage: liked ? "heart.slash" : "heart")
        }
        Button { AddToPlaylistSheet.present(app, [song]) } label: { Label("加入歌单", systemImage: "music.note.list") }
        if !song.isLocal && !song.unavailable {
            if app.downloads.keys.contains(song.key) {
                Button(role: .destructive) { app.downloads.delete(song.key) } label: { Label("删除下载", systemImage: "trash") }
            } else {
                Button { app.download([song]) } label: { Label("下载", systemImage: "arrow.down.circle") }
            }
        }
        if !song.isLocal {
            if !song.artist.isBlank {
                Button { app.openArtistByName(song) } label: { Label("歌手：\(song.artist)", systemImage: "person") }
            }
            if !song.album.isBlank, let id = song.cloudAlbumId {
                Button { app.push(.album(song.source, id, song.album)) } label: { Label("专辑：\(song.album)", systemImage: "square.stack") }
            }
        } else {
            if !song.artist.isBlank {
                Button { app.push(.localGroup(song.artist, app.localSongs.filter { $0.artist == song.artist })) } label: { Label("歌手：\(song.artist)", systemImage: "person") }
            }
            if !song.album.isBlank {
                Button { app.push(.localGroup(song.album, app.localSongs.filter { $0.album == song.album })) } label: { Label("专辑：\(song.album)", systemImage: "square.stack") }
            }
        }
        if song.isLocal || app.downloads.keys.contains(song.key) {
            Button { app.push(.quality(song)) } label: { Label("音质检测", systemImage: "waveform.badge.magnifyingglass") }
        }
        if let onRemove {
            Button(role: .destructive, action: onRemove) { Label("从歌单移除", systemImage: "minus.circle") }
        }
    }
}

struct SongRow: View {
    @Environment(AppModel.self) private var app
    var song: Song
    var index: Int? = nil
    var showSource = true
    var onRemove: (() -> Void)? = nil
    var onTap: () -> Void

    var body: some View {
        let isCurrent = app.player.current?.key == song.key
        HStack(spacing: 12) {
            if let index {
                Text("\(index)").font(.caption).foregroundStyle(.secondary).frame(width: 28)
            }
            Artwork(song: song, size: 48, cornerRadius: 8).frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(.body.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if showSource && !song.isLocal { Text(song.source.badge).font(.caption2).foregroundStyle(Color.accentColor) }
                    if app.downloads.keys.contains(song.key) {
                        Image(systemName: "arrow.down.circle.fill").font(.caption2).foregroundStyle(.green)
                    }
                    if song.vip { Tag(text: "VIP", color: .orange) }
                    if song.unavailable { Tag(text: "无版权", color: .red) }
                    Text(song.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if isCurrent {
                Image(systemName: "waveform").foregroundStyle(Color.accentColor).symbolEffect(.variableColor.iterative, isActive: app.player.isPlaying)
            } else if song.durationMs > 0 {
                Text(formatDuration(song.durationMs)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Menu {
                SongMenuItems(song: song, onRemove: onRemove)
            } label: {
                // 菜单里 .secondary 会变成淡化的强调色，要指定灰色
                Image(systemName: "ellipsis").foregroundStyle(Color(.secondaryLabel)).frame(width: 32, height: 40).contentShape(Rectangle())
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .opacity(song.unavailable && !app.settings.autoSwitchSource ? 0.4 : 1)
        .onTapGesture(perform: onTap)
        .contextMenu { SongMenuItems(song: song, onRemove: onRemove) }
    }
}

struct Tag: View {
    var text: String
    var color: Color
    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 3)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(color.opacity(0.7), lineWidth: 0.8))
    }
}

/// 歌单类页面：封面铺满顶部，名字、数量、播放 / 随机按钮，下面是歌曲列表。
struct SongCollectionView: View {
    @Environment(AppModel.self) private var app
    var title: String
    var subtitle: String
    var coverUrl: String?
    var songs: Load<[Song]>
    var showSource = true
    var onRetry: (() -> Void)? = nil
    /// 本地歌单：从歌单移除
    var onRemove: ((Song) -> Void)? = nil
    var extraMenu: AnyView? = nil

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                header
                switch songs {
                case .done(let list):
                    if list.isEmpty {
                        CenterMessage(title: "这里还没有歌曲")
                    } else {
                        ForEach(Array(list.enumerated()), id: \.offset) { i, s in
                            SongRow(song: s, index: i + 1, showSource: showSource, onRemove: onRemove.map { f in { f(s) } }) { app.play(list, i) }
                        }
                    }
                case .failed(let msg):
                    CenterMessage(title: "加载失败", message: msg, action: "重试", onAction: onRetry)
                default:
                    ProgressView().padding(40)
                }
            }
            .padding(.bottom, 24)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                let list = songs.value ?? []
                Menu {
                    Button { app.player.addToQueue(list); app.showToast("已加入播放队列") } label: { Label("全部加入播放队列", systemImage: "text.badge.plus") }
                    Button { AddToPlaylistSheet.present(app, list) } label: { Label("全部加入歌单", systemImage: "music.note.list") }
                    if list.contains(where: { !$0.isLocal }) {
                        Button { app.download(list) } label: { Label("全部下载", systemImage: "arrow.down.circle") }
                    }
                    if let extraMenu { extraMenu }
                } label: { Image(systemName: "ellipsis.circle") }
                .disabled(list.isEmpty && extraMenu == nil)
            }
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            RemoteImage(url: coverUrl ?? songs.value?.first?.coverUrl, size: 240, cornerRadius: 18)
                .frame(width: 240, height: 240)
                .shadow(color: .black.opacity(0.2), radius: 16, y: 8)
                .padding(.top, 12)
            VStack(spacing: 4) {
                Text(title).font(.title2.bold()).multilineTextAlignment(.center)
                if !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 24)
            let list = songs.value ?? []
            HStack(spacing: 12) {
                Button { app.play(list, 0) } label: {
                    Label("播放", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                Button { app.player.shuffleAll(list) } label: {
                    Label("随机播放", systemImage: "shuffle").frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(list.isEmpty)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }
}

/// 导航目标对应的页面。
struct RouteView: View {
    @Environment(AppModel.self) private var app
    var route: Route

    var body: some View {
        switch route {
        case .playlist(let p):
            let key = app.playlistKey(p)
            SongCollectionView(
                title: p.name,
                subtitle: "\(p.source.label) · \(p.trackCount) 首",
                coverUrl: p.coverUrl,
                songs: app.playlistPages[key] ?? .loading,
                showSource: false,
                onRetry: { app.openPlaylist(p, force: true) }
            )
            .task { app.openPlaylist(p) }
        case .songs(let title, let songs):
            SongCollectionView(title: title, subtitle: "\(songs.count) 首", coverUrl: nil, songs: .done(songs))
        case .recent:
            SongCollectionView(title: "最近播放", subtitle: "\(app.recent.count) 首", coverUrl: nil, songs: .done(app.recent))
        case .artist(let src, let id, let name):
            ArtistView(source: src, id: id, name: name)
        case .album(let src, let id, let name):
            AlbumView(source: src, id: id, name: name)
        case .login(let src):
            LoginView(source: src)
        case .settings:
            SettingsView()
        case .settingsPage(let page):
            SettingsPageView(page: page)
        case .localPlaylist(let id):
            LocalPlaylistView(id: id)
        case .localGroup(let title, let songs):
            SongCollectionView(title: title, subtitle: "\(songs.count) 首", coverUrl: nil, songs: .done(songs), showSource: false)
        case .downloads:
            DownloadsView()
        case .effects:
            EffectsView()
        case .stats:
            StatsView()
        case .quality(let s):
            QualityView(song: s)
        case .storage:
            StorageView()
        }
    }
}

struct ArtistView: View {
    @Environment(AppModel.self) private var app
    var source: SongSource
    var id: String
    var name: String

    var body: some View {
        let load = app.artistPages["\(source.rawValue):\(id)"] ?? .loading
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                switch load {
                case .done(let page):
                    VStack(spacing: 10) {
                        RemoteImage(url: page.artist.picUrl, size: 180, cornerRadius: 90)
                            .frame(width: 180, height: 180)
                            .padding(.top, 12)
                        Text(page.artist.name).font(.title.bold())
                        Text("\(page.artist.songCount) 首歌曲 · \(page.artist.albumCount) 张专辑").font(.subheadline).foregroundStyle(.secondary)
                        if !page.artist.brief.isEmpty {
                            Text(page.artist.brief).font(.footnote).foregroundStyle(.secondary).lineLimit(3).padding(.horizontal, 24)
                        }
                        HStack(spacing: 12) {
                            Button { app.play(page.hotSongs, 0) } label: { Label("播放热门", systemImage: "play.fill").frame(maxWidth: .infinity) }
                            Button { app.player.shuffleAll(page.hotSongs) } label: { Label("随机播放", systemImage: "shuffle").frame(maxWidth: .infinity) }
                        }
                        .buttonStyle(.bordered).controlSize(.large).padding(.horizontal, 16)
                    }
                    .frame(maxWidth: .infinity)
                    SectionTitle(title: "热门歌曲")
                    ForEach(Array(page.hotSongs.prefix(10).enumerated()), id: \.offset) { i, s in
                        SongRow(song: s, index: i + 1, showSource: false) { app.play(page.hotSongs, i) }
                    }
                    if page.hotSongs.count > 10 {
                        NavigationLink(value: Route.songs("\(page.artist.name) 的热门歌曲", page.hotSongs)) {
                            Text("查看全部 \(page.hotSongs.count) 首").font(.subheadline).padding(16)
                        }
                    }
                    if !page.albums.isEmpty {
                        SectionTitle(title: "专辑")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(page.albums, id: \.id) { a in
                                    NavigationLink(value: Route.album(a.source, a.id, a.name)) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            RemoteImage(url: a.coverUrl, size: 140, cornerRadius: 12).frame(width: 140, height: 140)
                                            Text(a.name).font(.subheadline).lineLimit(1)
                                            Text(a.publishDate).font(.caption).foregroundStyle(.secondary)
                                        }
                                        .frame(width: 140)
                                    }
                                    .buttonStyle(BouncyStyle())
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                case .failed(let m):
                    CenterMessage(title: "加载失败", message: m, action: "重试") { app.openArtist(source, id, force: true) }
                default:
                    ProgressView().frame(maxWidth: .infinity).padding(60)
                }
            }
            .padding(.bottom, 24)
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task { app.openArtist(source, id) }
    }
}

struct AlbumView: View {
    @Environment(AppModel.self) private var app
    var source: SongSource
    var id: String
    var name: String

    var body: some View {
        let load = app.albumPages["\(source.rawValue):\(id)"] ?? .loading
        let page = load.value
        let songs: Load<[Song]> = {
            switch load {
            case .done(let p): return .done(p.songs)
            case .failed(let m): return .failed(m)
            default: return .loading
            }
        }()
        SongCollectionView(
            title: page?.album.name ?? name,
            subtitle: [page?.album.artist, page?.album.publishDate].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
            coverUrl: page?.album.coverUrl,
            songs: songs,
            showSource: false,
            onRetry: { app.openAlbum(source, id, force: true) }
        )
        .task { app.openAlbum(source, id) }
    }
}
