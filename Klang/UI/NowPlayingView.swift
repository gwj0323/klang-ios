import SwiftUI

/// 沉浸式播放页：随封面变色的流动背景；封面页 / 歌词页左右切换；歌名、进度条、控制按钮。
struct NowPlayingView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    // 自动化测试：-debugScreen lyrics 直接打开歌词页
    @State private var page = UserDefaults.standard.string(forKey: "debugScreen") == "lyrics" ? 1 : 0
    @State private var palette = CoverPalette.default
    @State private var queueSheet = false
    @State private var commentsSheet = false
    @State private var offsetSheet = false
    @State private var playlistSheet = false
    @State private var effectsSheet = false
    @State private var shareSheet = false
    @State private var dragY: CGFloat = 0

    var body: some View {
        let p = app.player
        let song = p.current
        ZStack {
            FluidBackground(palette: palette, playing: p.isPlaying)
                .animation(.easeInOut(duration: 1.2), value: palette)

            VStack(spacing: 0) {
                topBar(song)
                TabView(selection: $page) {
                    coverPage(song).tag(0)
                    LyricsPane().padding(.horizontal, 20).tag(1)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                titleRow(song)
                SeekBar()
                    .padding(.horizontal, 24)
                controls
                bottomRow
            }
            .foregroundStyle(.white)
        }
        .offset(y: dragY)
        .gesture(
            DragGesture(minimumDistance: 24)
                .onChanged { v in if v.translation.height > 0 && abs(v.translation.height) > abs(v.translation.width) { dragY = v.translation.height } }
                .onEnded { v in
                    if v.translation.height > 160 || v.predictedEndTranslation.height > 400 { dismiss() }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { dragY = 0 }
                }
        )
        .task(id: song?.key) {
            guard app.settings.coverTheme, let song, let img = await ImageLoader.shared.image(song.coverUrl, size: 200) else {
                palette = .default
                return
            }
            let pal = await Task.detached { CoverPalette.from(img) }.value
            palette = pal
        }
        .sheet(isPresented: $queueSheet) { QueueSheet() }
        .sheet(isPresented: $commentsSheet) { CommentsSheet() }
        .sheet(isPresented: $offsetSheet) { LyricOffsetSheet() }
        .sheet(isPresented: $playlistSheet) {
            if let s = song { AddToPlaylistSheet(songs: [s]) }
        }
        .sheet(isPresented: $shareSheet) {
            if let s = song, case .ready(let lines) = app.lyrics { LyricShareSheet(song: s, lines: lines) }
        }
        .sheet(isPresented: $effectsSheet) {
            NavigationStack { EffectsView() }.presentationDetents([.large])
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = app.settings.keepScreenOn }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .preferredColorScheme(.dark)
        .statusBarHidden(false)
    }

    private func topBar(_ song: Song?) -> some View {
        VStack(spacing: 4) {
            Capsule().fill(.white.opacity(0.45)).frame(width: 36, height: 5).padding(.top, 6)
            HStack {
                Button { dismiss() } label: { Image(systemName: "chevron.down").font(.title3.weight(.semibold)).frame(width: 44, height: 44) }
                Spacer()
                VStack(spacing: 2) {
                    Text(app.player.fmActive ? "私人 FM" : (song?.source.label ?? "")).font(.footnote).foregroundStyle(.white.opacity(0.8))
                    HStack(spacing: 10) {
                        ForEach(Array(["封面", "歌词"].enumerated()), id: \.offset) { i, label in
                            Button { withAnimation { page = i } } label: {
                                Text(label).font(.caption.weight(page == i ? .bold : .regular))
                                    .foregroundStyle(.white.opacity(page == i ? 1 : 0.45))
                            }
                        }
                    }
                }
                Spacer()
                moreMenu(song)
            }
            .padding(.horizontal, 8)
        }
    }

    private func moreMenu(_ song: Song?) -> some View {
        Menu {
            if let song {
                Button { playlistSheet = true } label: { Label("加入歌单", systemImage: "text.badge.plus") }
                if !song.isLocal {
                    if app.downloads.keys.contains(song.key) {
                        Label("已下载", systemImage: "checkmark.circle")
                    } else {
                        Button { app.download([song]) } label: { Label("下载", systemImage: "arrow.down.circle") }
                    }
                }
                if !song.isLocal, !song.artist.isBlank {
                    Button { app.openArtistByName(song) } label: { Label("歌手：\(song.artist)", systemImage: "person") }
                }
                if !song.isLocal, let id = song.cloudAlbumId, !song.album.isBlank {
                    Button { app.push(.album(song.source, id, song.album)) } label: { Label("专辑：\(song.album)", systemImage: "square.stack") }
                }
                if song.isLocal || app.downloads.keys.contains(song.key) {
                    Button { app.push(.quality(song)) } label: { Label("音质检测", systemImage: "waveform.badge.magnifyingglass") }
                }
            }
            Button { effectsSheet = true } label: { Label("音效与均衡器", systemImage: "slider.vertical.3") }
            Button { offsetSheet = true } label: { Label("歌词时间校准", systemImage: "timer") }
            Button { app.reloadLyrics() } label: { Label("重新查找歌词", systemImage: "arrow.clockwise") }
            if case .ready = app.lyrics {
                Button { shareSheet = true } label: { Label("歌词卡片", systemImage: "photo.on.rectangle") }
            }
            Menu {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { s in
                    Button { app.player.setSpeed(Float(s)) } label: {
                        if Float(s) == app.player.speed { Label("\(s, specifier: "%g")×", systemImage: "checkmark") } else { Text("\(s, specifier: "%g")×") }
                    }
                }
            } label: { Label("播放速度", systemImage: "gauge.with.dots.needle.67percent") }
            Menu {
                ForEach([15, 30, 45, 60, 90], id: \.self) { m in
                    Button("\(m) 分钟后") { app.setSleepTimer(minutes: m) }
                }
                if app.sleepAt != nil { Button("关闭定时", role: .destructive) { app.setSleepTimer(minutes: 0) } }
            } label: { Label(app.sleepAt != nil ? "睡眠定时（已开启）" : "睡眠定时", systemImage: "moon.zzz") }
        } label: {
            Image(systemName: "ellipsis").font(.title3).frame(width: 44, height: 44)
        }
    }

    private func coverPage(_ song: Song?) -> some View {
        VStack(spacing: 24) {
            Spacer(minLength: 24)
            Artwork(song: song, size: 600, cornerRadius: 14)
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
                .scaleEffect(app.player.isPlaying ? 1 : 0.88)
                .animation(.spring(response: 0.5, dampingFraction: 0.7), value: app.player.isPlaying)
                .onTapGesture { withAnimation { page = 1 } }
            CoverLyricLine()
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 24)
    }

    private func titleRow(_ song: Song?) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(song?.title ?? "").font(.title2.bold()).lineLimit(1)
                HStack(spacing: 0) {
                    Text(song?.artistText ?? "").foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                        .onTapGesture {
                            if let s = song, !s.isLocal, !s.artist.isBlank { app.openArtistByName(s) }
                        }
                    if let a = song?.album, !a.isEmpty {
                        Text(" · ").foregroundStyle(.white.opacity(0.5))
                        Text(a).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                            .onTapGesture {
                                if let s = song, let id = s.cloudAlbumId { app.push(.album(s.source, id, s.album)) }
                            }
                    }
                }
                .font(.body)
            }
            Spacer()
            if let song {
                if song.source == .netease && app.player.fmActive {
                    Button { app.fmTrashCurrent() } label: { Image(systemName: "hand.thumbsdown").frame(width: 44, height: 44) }
                        .foregroundStyle(.white.opacity(0.8))
                }
                let liked = app.isLiked(song)
                Button { app.toggleLike(song) } label: {
                    Image(systemName: liked ? "heart.fill" : "heart").font(.title3)
                        .foregroundStyle(liked ? Color(red: 1, green: 0.35, blue: 0.43) : .white)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                }
                if song.source == .netease {
                    Button { commentsSheet = true } label: { Image(systemName: "bubble.left").font(.title3).frame(width: 44, height: 44) }
                }
            }
        }
        .padding(.leading, 24)
        .padding(.trailing, 12)
    }

    private var controls: some View {
        let p = app.player
        return HStack {
            Button { p.toggleShuffle() } label: {
                Image(systemName: "shuffle").font(.title3).foregroundStyle(p.shuffle ? palette.accent : .white.opacity(0.6)).frame(width: 44, height: 44)
            }
            Spacer()
            Button { p.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 30)).frame(width: 56, height: 56) }
                .buttonStyle(BouncyStyle(scale: 0.85))
            Spacer()
            Button { Haptics.tap(); p.togglePlay() } label: {
                Image(systemName: p.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.black)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 72, height: 72)
                    .background(.white, in: Circle())
            }
            .buttonStyle(BouncyStyle(scale: 0.9))
            Spacer()
            Button { p.next() } label: { Image(systemName: "forward.fill").font(.system(size: 30)).frame(width: 56, height: 56) }
                .buttonStyle(BouncyStyle(scale: 0.85))
                .disabled(!p.hasNext)
                .opacity(p.hasNext ? 1 : 0.4)
            Spacer()
            Button { p.cycleRepeat() } label: {
                Image(systemName: p.repeatMode == .one ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(p.repeatMode != .off ? palette.accent : .white.opacity(0.6)).frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var bottomRow: some View {
        HStack {
            Button { app.setSleepTimer(minutes: app.sleepAt == nil ? 30 : 0) } label: {
                Image(systemName: "moon.zzz").foregroundStyle(app.sleepAt != nil ? palette.accent : .white.opacity(0.6)).frame(width: 44, height: 44)
            }
            Spacer()
            Button { queueSheet = true } label: {
                Image(systemName: "list.bullet").foregroundStyle(.white.opacity(0.8)).frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

/// 进度条：拖动时只改显示，松手才跳转。
struct SeekBar: View {
    @Environment(AppModel.self) private var app
    @State private var dragging: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let p = app.player
            let dur = max(1, Double(p.durationMs))
            let pos = p.current == nil ? 0 : Double(p.positionMs > 0 ? p.positionMs : p.restoredPositionMs)
            let frac = dragging ?? min(1, pos / dur)
            VStack(spacing: 4) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25)).frame(height: dragging == nil ? 4 : 8)
                        Capsule().fill(.white).frame(width: max(0, g.size.width * frac), height: dragging == nil ? 4 : 8)
                    }
                    .frame(height: 20)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { v in dragging = min(1, max(0, v.location.x / g.size.width)) }
                            .onEnded { _ in
                                if let d = dragging { p.seek(to: Int64(d * dur)) }
                                dragging = nil
                            }
                    )
                    .animation(.easeOut(duration: 0.15), value: dragging == nil)
                }
                .frame(height: 20)
                HStack {
                    Text(formatDuration(Int64(frac * dur)))
                    Spacer()
                    Text(formatDuration(p.durationMs))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.7))
            }
        }
    }
}

/// 封面页下方的当前一句歌词：换句时旧句上移淡出、新句从下方淡入。
struct CoverLyricLine: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let text: String = {
                guard case .ready(let lines) = app.lyrics else { return "" }
                let i = LrcParser.activeIndex(lines, app.player.positionMs + app.lyricOffset)
                return lines.indices.contains(i) ? lines[i].text : ""
            }()
            Text(text)
                .font(.headline)
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(text)
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .move(edge: .top).combined(with: .opacity)))
                .animation(.spring(response: 0.45, dampingFraction: 0.9), value: text)
        }
        .clipped()
    }
}

/// 播放队列：点按跳转、拖动排序、左滑移除。
struct QueueSheet: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let p = app.player
        NavigationStack {
            List {
                ForEach(Array(p.queue.enumerated()), id: \.offset) { i, s in
                    HStack(spacing: 12) {
                        Artwork(song: s, size: 40, cornerRadius: 6).frame(width: 40, height: 40)
                        VStack(alignment: .leading) {
                            Text(s.title).lineLimit(1).foregroundStyle(i == p.index ? Color.accentColor : .primary)
                            Text(s.artistText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if i == p.index { Image(systemName: "waveform").foregroundStyle(Color.accentColor) }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { p.jump(to: i) }
                    .deleteDisabled(i == p.index)
                }
                .onDelete { idx in idx.sorted(by: >).forEach { p.removeAt($0) } }
                .onMove { from, to in
                    if let f = from.first { p.move(from: f, to: to > f ? to - 1 : to) }
                }
            }
            .navigationTitle("播放队列 · \(p.queue.count) 首")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("清空") { p.clearQueue() } }
                ToolbarItem(placement: .topBarTrailing) { EditButton() }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 网易云热门评论。
struct CommentsSheet: View {
    @Environment(AppModel.self) private var app
    @State private var load: Load<([Comment], Int64)> = .loading

    var body: some View {
        NavigationStack {
            Group {
                switch load {
                case .done(let (list, _)):
                    List(Array(list.enumerated()), id: \.offset) { _, c in
                        HStack(alignment: .top, spacing: 10) {
                            RemoteImage(url: c.avatarUrl, size: 36, cornerRadius: 18).frame(width: 36, height: 36)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(c.nickname).font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Label("\(c.likes)", systemImage: "hand.thumbsup").font(.caption).foregroundStyle(.secondary)
                                }
                                Text(c.content).font(.body)
                                if let r = c.replyTo {
                                    Text(r).font(.footnote).foregroundStyle(.secondary).padding(8)
                                        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                case .failed(let m): CenterMessage(title: m)
                default: ProgressView()
                }
            }
            .navigationTitle(load.value.map { "热门评论 · 共 \($0.1) 条" } ?? "热门评论")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .task {
            guard let s = app.player.current else { return }
            if let r = await app.netease.hotComments(s.id) { load = .done(r) } else { load = .failed("评论加载失败") }
        }
    }
}

/// 歌词时间校准：整体提前 / 延后，按歌曲保存。
struct LyricOffsetSheet: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 20) {
            Text("歌词时间校准").font(.headline).padding(.top, 20)
            Text(app.lyricOffset == 0 ? "未调整" : String(format: "%@%.1f 秒", app.lyricOffset > 0 ? "提前 " : "延后 ", Double(abs(app.lyricOffset)) / 1000))
                .font(.title3.monospacedDigit())
            HStack(spacing: 16) {
                Button("延后 0.5 秒") { app.nudgeLyricOffset(-500) }
                Button("提前 0.5 秒") { app.nudgeLyricOffset(500) }
            }
            .buttonStyle(.bordered)
            Button("重置", role: .destructive) { app.resetLyricOffset() }
            Text("也可以在歌词页长按正在唱的那一句，自动对齐。").font(.footnote).foregroundStyle(.secondary)
            Spacer()
        }
        .padding()
        .presentationDetents([.height(300)])
    }
}
