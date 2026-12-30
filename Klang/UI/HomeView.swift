import SwiftUI

/// 首页信息流：每日推荐聚焦卡 → 为你定制 → 最近播放 → 推荐歌单 → 排行榜 → 新歌速递 → 热门歌单。
/// 公共内容不登录也有；各块先显示缓存，加载中显示骨架占位。
struct HomeView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let home = app.home
        let loggedIn = app.neteaseAccount != nil
        let anyLogin = loggedIn || app.qqAccount != nil || app.biliAccount != nil
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !anyLogin { loginBanner }

                if let daily = home.neteaseDaily.value, !daily.isEmpty {
                    DailySpotlight(songs: daily)
                } else if loggedIn && home.neteaseDaily.isLoading {
                    RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(.secondarySystemFill))
                        .frame(height: 168).padding(.horizontal, 16).padding(.vertical, 8)
                }

                if loggedIn {
                    HStack(spacing: 12) {
                        QuickTile(title: "私人 FM", subtitle: "根据口味推荐", icon: "dot.radiowaves.left.and.right") { app.startPersonalFm() }
                        QuickTile(title: "我喜欢", subtitle: "网易云", icon: "heart.fill") {
                            if let liked = home.neteasePlaylists.value?.first(where: \.isLiked) { app.push(.playlist(liked)) }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 6)
                }
                if let radar = home.qqRadar.value, !radar.isEmpty {
                    HStack(spacing: 12) {
                        QuickTile(title: "雷达推荐", subtitle: "QQ 音乐 · \(radar.count) 首", icon: "dot.radiowaves.up.forward") {
                            app.push(.songs("雷达推荐", radar))
                        }
                        QuickTile(title: "我喜欢", subtitle: "QQ 音乐", icon: "heart") {
                            if let liked = home.qqPlaylists.value?.first(where: \.isLiked) { app.push(.playlist(liked)) }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 6)
                }

                if !app.recent.isEmpty {
                    SectionTitle(title: "最近播放", action: "全部播放") { app.play(app.recent, 0) }
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(Array(app.recent.prefix(20).enumerated()), id: \.offset) { i, s in
                                Button { app.play(app.recent, i) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Artwork(song: s, size: 112, cornerRadius: 12).frame(width: 112, height: 112)
                                        Text(s.title).font(.subheadline).lineLimit(1)
                                        Text(s.artistText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    .frame(width: 112)
                                }
                                .buttonStyle(BouncyStyle())
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                playlistShelf("推荐歌单", home.recommendPlaylists)

                switch home.toplists {
                case .done(let lists) where !lists.isEmpty:
                    SectionTitle(title: "排行榜")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 12) {
                            ForEach(lists, id: \.id) { p in
                                Button { app.push(.playlist(p)) } label: { ChartCard(p: p) }.buttonStyle(BouncyStyle(scale: 0.96))
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                case .loading:
                    SectionTitle(title: "排行榜")
                    Skeleton(width: 300, height: 112)
                default: EmptyView()
                }

                switch home.newSongs {
                case .done(let songs) where !songs.isEmpty:
                    SectionTitle(title: "新歌速递", action: "全部播放") { app.play(songs, 0) }
                    SongGrid(songs: songs)
                case .loading:
                    SectionTitle(title: "新歌速递")
                    Skeleton(width: 300, height: 180)
                default: EmptyView()
                }

                switch home.biliHot {
                case .done(let songs) where !songs.isEmpty:
                    SectionTitle(title: "B站音乐热门", action: "全部播放") { app.play(songs, 0) }
                    SongGrid(songs: songs)
                case .loading:
                    SectionTitle(title: "B站音乐热门")
                    Skeleton(width: 300, height: 180)
                default: EmptyView()
                }

                if app.qqAccount != nil { playlistShelf("QQ 音乐歌单", home.qqPlaylists) }
                if app.biliAccount != nil { playlistShelf("B站收藏夹", home.biliPlaylists) }
                playlistShelf("热门歌单", home.hotPlaylists)
                Color.clear.frame(height: 24)
            }
        }
        .refreshable {
            app.pullRefreshHome()
            try? await Task.sleep(nanoseconds: 800_000_000)
        }
        .navigationTitle(greeting())
    }

    @ViewBuilder
    private func playlistShelf(_ title: String, _ load: Load<[CloudPlaylist]>) -> some View {
        switch load {
        case .done(let lists) where !lists.isEmpty:
            SectionTitle(title: title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(lists, id: \.id) { p in
                        Button { app.push(.playlist(p)) } label: { PlaylistCard(p: p) }.buttonStyle(BouncyStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
        case .loading:
            SectionTitle(title: title)
            Skeleton(width: 140, height: 186)
        default:
            EmptyView()
        }
    }

    private var loginBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("登录以查看每日推荐").font(.subheadline.weight(.semibold))
            HStack {
                ForEach([SongSource.netease, .qq, .bili], id: \.self) { s in
                    Button { app.push(.login(s)) } label: { Text(s.label).lineLimit(1).minimumScaleFactor(0.6) }
                        .buttonStyle(.bordered)
                        .tint(ServiceStyle.color(s))
                }
            }
            .font(.subheadline)
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 16).padding(.vertical, 6)
    }
}

/// 每日推荐聚焦卡：首曲封面铺底压暗，日期、曲目串、播放按钮。
struct DailySpotlight: View {
    @Environment(AppModel.self) private var app
    var songs: [Song]

    var body: some View {
        let day = Calendar.current.dateComponents([.month, .day], from: Date())
        Button { app.push(.songs("每日推荐", songs)) } label: {
            ZStack(alignment: .topLeading) {
                Artwork(song: songs.first, size: 400, cornerRadius: 0)
                    .frame(maxWidth: .infinity).frame(height: 168).clipped()
                LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(day.month ?? 1)月\(day.day ?? 1)日").font(.subheadline).foregroundStyle(.white.opacity(0.8))
                    Text("每日推荐").font(.title2.bold()).foregroundStyle(.white)
                    Spacer()
                    HStack(alignment: .bottom) {
                        (Text("\(songs.count) 首").bold().foregroundColor(.white) +
                            Text(songs.prefix(8).map { " · " + $0.title }.joined()))
                            .font(.caption).foregroundStyle(.white.opacity(0.78)).lineLimit(2)
                        Spacer(minLength: 12)
                        Button { app.play(songs, 0) } label: {
                            Image(systemName: "play.fill").font(.title2).foregroundStyle(.black)
                                .frame(width: 48, height: 48).background(.white, in: Circle())
                        }
                        .buttonStyle(BouncyStyle(scale: 0.9))
                    }
                }
                .padding(16)
            }
            .frame(height: 168)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(BouncyStyle(scale: 0.97))
        .padding(.horizontal, 16).padding(.vertical, 8)
    }
}

struct QuickTile: View {
    var title: String
    var subtitle: String
    var icon: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title3).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(BouncyStyle())
        .foregroundStyle(.primary)
    }
}

struct PlaylistCard: View {
    var p: CloudPlaylist

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                RemoteImage(url: p.coverUrl, size: 140, cornerRadius: 14).frame(width: 140, height: 140)
                if !p.subtitle.isEmpty {
                    HStack(spacing: 2) {
                        Image(systemName: "play.fill").font(.system(size: 8))
                        Text(p.subtitle.replacingOccurrences(of: "次播放", with: "")).font(.caption2)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.35), in: Capsule())
                    .padding(6)
                }
            }
            Text(p.name).font(.subheadline).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
        }
        .frame(width: 140)
        .foregroundStyle(.primary)
    }
}

/// 排行榜卡：封面 + 榜名 + 前三首。
struct ChartCard: View {
    var p: CloudPlaylist

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: p.coverUrl, size: 96, cornerRadius: 12).frame(width: 96, height: 96)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(p.name).font(.subheadline.bold()).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(p.subtitle.components(separatedBy: "\n").prefix(3), id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(8)
        .frame(width: 300, height: 112)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .foregroundStyle(.primary)
    }
}

/// 三行横向翻页的歌曲网格（新歌速递）。
struct SongGrid: View {
    @Environment(AppModel.self) private var app
    var songs: [Song]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHGrid(rows: Array(repeating: GridItem(.fixed(64), spacing: 0), count: 3), spacing: 12) {
                ForEach(Array(songs.enumerated()), id: \.offset) { i, s in
                    Button { app.play(songs, i) } label: {
                        HStack(spacing: 12) {
                            Artwork(song: s, size: 52, cornerRadius: 10).frame(width: 52, height: 52)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).font(.body).lineLimit(1)
                                Text(s.artistText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(width: 300)
                        .foregroundStyle(.primary)
                    }
                    .buttonStyle(BouncyStyle(scale: 0.97))
                    .contextMenu { SongMenuItems(song: s) }
                }
            }
            .padding(.horizontal, 16)
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .frame(height: 192)
    }
}
