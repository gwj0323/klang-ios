import SwiftUI

enum SearchTab: String, CaseIterable { case songs = "单曲", artists = "歌手", albums = "专辑", playlists = "歌单" }

/// 搜索：热搜、搜索历史、输入联想；结果分单曲 / 歌手 / 专辑 / 歌单。
struct SearchView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var submitted = ""
    @State private var tab: SearchTab = .songs
    @State private var hot: [String] = []
    @State private var suggestions: [String] = []
    @State private var songs: Load<[Song]> = .idle
    @State private var artists: Load<[Artist]> = .idle
    @State private var albums: Load<[Album]> = .idle
    @State private var playlists: Load<[CloudPlaylist]> = .idle
    @State private var source: SongSource = SongSource(rawValue: Settings.shared.searchSource) ?? .netease

    /// 各来源能搜的类型：B 站只有视频和 UP 主，本地只有歌曲
    private var tabs: [SearchTab] {
        switch source {
        case .bili: return [.songs, .artists]
        case .local: return [.songs]
        default: return SearchTab.allCases
        }
    }

    var body: some View {
        List {
            Picker("来源", selection: $source) {
                ForEach([SongSource.netease, .qq, .bili, .local], id: \.self) { Text($0 == .local ? "本地" : $0.badge).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden)
            if submitted.isEmpty || query != submitted {
                if !query.isEmpty && !suggestions.isEmpty {
                    Section {
                        ForEach(suggestions, id: \.self) { s in
                            Button { submit(s) } label: { Label(s, systemImage: "magnifyingglass") }.foregroundStyle(.primary)
                        }
                    }
                } else {
                    idleContent
                }
            } else {
                if tabs.count > 1 {
                    Picker("类型", selection: $tab) {
                        ForEach(tabs, id: \.self) { Text(source == .bili && $0 == .songs ? "视频" : source == .bili && $0 == .artists ? "UP 主" : $0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowSeparator(.hidden)
                }
                results
            }
        }
        .listStyle(.plain)
        .navigationTitle("搜索")
        .searchable(text: $query, prompt: source == .bili ? "音乐区视频、UP 主" : source == .local ? "本地歌曲" : "歌曲、歌手、专辑、歌单")
        .onSubmit(of: .search) { submit(query) }
        .task(id: source) {
            hot = []
            switch source {
            case .netease: hot = await app.netease.hotSearches()
            case .qq: hot = await app.qq.hotSearches()
            case .bili: hot = await app.bili.hotSearches()
            case .local: hot = []
            }
        }
        .onChange(of: source) { _, s in
            app.settings.searchSource = s.rawValue
            if !tabs.contains(tab) { tab = .songs }
            songs = .idle; artists = .idle; albums = .idle; playlists = .idle
            if !submitted.isEmpty { loadTab(force: true) }
        }
        .task(id: query) {
            let kw = query.trimmingCharacters(in: .whitespaces)
            guard !kw.isEmpty, kw != submitted, source == .netease else { suggestions = []; return }
            try? await Task.sleep(nanoseconds: 280_000_000)
            if Task.isCancelled { return }
            let s = await app.netease.suggest(kw)
            if Task.isCancelled { return }
            suggestions = Array(s.prefix(8))
        }
        .onChange(of: tab) { _, _ in loadTab() }
        #if DEBUG
        .task { if DebugHarness.screen == "searchresult" { submit("周杰伦") } }
        #endif
    }

    @ViewBuilder
    private var idleContent: some View {
        if !app.settings.searchHistory.isEmpty {
            Section {
                FlowChips(items: app.settings.searchHistory) { submit($0) }
                    .listRowSeparator(.hidden)
            } header: {
                HStack {
                    Text("搜索历史")
                    Spacer()
                    Button("清空") { app.settings.searchHistory = [] }.font(.caption)
                }
            }
        }
        if !hot.isEmpty {
            Section("热搜榜") {
                ForEach(Array(hot.prefix(20).enumerated()), id: \.offset) { i, s in
                    Button { submit(s) } label: {
                        HStack(spacing: 12) {
                            Text("\(i + 1)").font(.subheadline.bold().monospacedDigit())
                                .foregroundStyle(i < 3 ? Color.red : .secondary).frame(width: 24)
                            Text(s).foregroundStyle(.primary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        switch tab {
        case .songs:
            loadSection(songs) { list in
                ForEach(Array(list.enumerated()), id: \.offset) { i, s in
                    SongRow(song: s, showSource: false) { app.play(list, i) }
                        .listRowInsets(EdgeInsets())
                }
            }
        case .artists:
            loadSection(artists) { list in
                ForEach(list, id: \.id) { a in
                    NavigationLink(value: Route.artist(a.source, a.id, a.name)) {
                        HStack(spacing: 12) {
                            RemoteImage(url: a.picUrl, size: 52, cornerRadius: 26).frame(width: 52, height: 52)
                            VStack(alignment: .leading) {
                                Text(a.name)
                                Text("\(a.songCount) 首歌曲 · \(a.albumCount) 张专辑").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        case .albums:
            loadSection(albums) { list in
                ForEach(list, id: \.id) { a in
                    NavigationLink(value: Route.album(a.source, a.id, a.name)) {
                        HStack(spacing: 12) {
                            RemoteImage(url: a.coverUrl, size: 52, cornerRadius: 8).frame(width: 52, height: 52)
                            VStack(alignment: .leading) {
                                Text(a.name).lineLimit(1)
                                Text([a.artist, a.publishDate].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        case .playlists:
            loadSection(playlists) { list in
                ForEach(list, id: \.id) { p in
                    NavigationLink(value: Route.playlist(p)) {
                        HStack(spacing: 12) {
                            RemoteImage(url: p.coverUrl, size: 52, cornerRadius: 8).frame(width: 52, height: 52)
                            VStack(alignment: .leading) {
                                Text(p.name).lineLimit(1)
                                Text("\(p.trackCount) 首 · \(p.subtitle)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func loadSection<T, C: View>(_ load: Load<[T]>, @ViewBuilder content: @escaping ([T]) -> C) -> some View {
        switch load {
        case .done(let list):
            if list.isEmpty { Text("没有找到相关结果").foregroundStyle(.secondary) } else { content(list) }
        case .failed(let m):
            VStack {
                Text(m).foregroundStyle(.secondary)
                Button("重试") { loadTab(force: true) }
            }
        default:
            ProgressView().frame(maxWidth: .infinity).listRowSeparator(.hidden)
        }
    }

    private func submit(_ q: String) {
        let kw = q.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return }
        query = kw
        submitted = kw
        suggestions = []
        var h = app.settings.searchHistory.filter { $0.caseInsensitiveCompare(kw) != .orderedSame }
        h.insert(kw, at: 0)
        app.settings.searchHistory = Array(h.prefix(20))
        songs = .idle; artists = .idle; albums = .idle; playlists = .idle
        loadTab()
    }

    private func loadTab(force: Bool = false) {
        let kw = submitted
        guard !kw.isEmpty else { return }
        let src = source
        let ne = app.netease, qq = app.qq, bili = app.bili
        switch tab {
        case .songs:
            guard force || songs.value == nil else { return }
            songs = .loading
            if src == .local {
                songs = .done(app.librarySongs.filter {
                    $0.title.localizedCaseInsensitiveContains(kw) || $0.artist.localizedCaseInsensitiveContains(kw) || $0.album.localizedCaseInsensitiveContains(kw)
                })
                return
            }
            Task {
                do {
                    let r: [Song]
                    switch src {
                    case .qq: r = try await qq.search(kw)
                    case .bili: r = try await bili.search(kw)
                    default: r = try await ne.search(kw)
                    }
                    if source == src && submitted == kw { songs = .done(r) }
                } catch { if source == src && submitted == kw { songs = .failed(error.localizedDescription) } }
            }
        case .artists:
            guard force || artists.value == nil else { return }
            artists = .loading
            Task {
                do {
                    let r: [Artist]
                    switch src {
                    case .qq: r = try await qq.searchArtists(kw)
                    case .bili: r = try await bili.searchUsers(kw)
                    default: r = try await ne.searchArtists(kw)
                    }
                    if source == src && submitted == kw { artists = .done(r) }
                } catch { if source == src && submitted == kw { artists = .failed(error.localizedDescription) } }
            }
        case .albums:
            guard force || albums.value == nil else { return }
            albums = .loading
            Task {
                do {
                    let r = try await (src == .qq ? qq.searchAlbums(kw) : ne.searchAlbums(kw))
                    if source == src && submitted == kw { albums = .done(r) }
                } catch { if source == src && submitted == kw { albums = .failed(error.localizedDescription) } }
            }
        case .playlists:
            guard force || playlists.value == nil else { return }
            playlists = .loading
            Task {
                do {
                    let r = try await (src == .qq ? qq.searchPlaylists(kw) : ne.searchPlaylists(kw))
                    if source == src && submitted == kw { playlists = .done(r) }
                } catch { if source == src && submitted == kw { playlists = .failed(error.localizedDescription) } }
            }
        }
    }
}

/// 自动换行的标签（搜索历史）。
struct FlowChips: View {
    var items: [String]
    var onTap: (String) -> Void

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(items, id: \.self) { s in
                Button { onTap(s) } label: {
                    Text(s).font(.subheadline).lineLimit(1)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color(.secondarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// 简单的流式布局：放不下就换行。
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        let h = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * (lineSpacing ?? spacing)
        let w = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? w, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - s.height)), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += row.height + (lineSpacing ?? spacing)
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ maxW: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let s = subviews[i].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].items.isEmpty ? s.width : rows[rows.count - 1].width + spacing + s.width
            if needed > maxW && !rows[rows.count - 1].items.isEmpty {
                rows.append(Row())
            }
            var r = rows[rows.count - 1]
            r.width = r.items.isEmpty ? s.width : r.width + spacing + s.width
            r.height = max(r.height, s.height)
            r.items.append(i)
            rows[rows.count - 1] = r
        }
        return rows.filter { !$0.items.isEmpty }
    }
}
