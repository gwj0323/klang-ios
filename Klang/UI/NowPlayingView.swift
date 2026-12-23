import AVKit
import SwiftUI

/// 沉浸式播放页：随封面变色的流动背景；封面页 / 歌词页左右切换；歌名、进度条、控制按钮。
struct NowPlayingView: View {
    @Environment(AppModel.self) private var app
    /// 外壳铺满整个屏幕，状态栏和底部横条的高度由它传进来
    var insets: EdgeInsets
    @State private var page = 0
    @State private var palette = CoverPalette.default
    @State private var queueSheet = false
    @State private var commentsSheet = false
    @State private var offsetSheet = false
    @State private var playlistSheet = false
    @State private var effectsSheet = false
    @State private var shareSheet = false
    @State private var qualitySong: Song?
    /// 打开动画结束前只画轻的东西（静止背景、不建歌词页），动画不掉帧
    @State private var settled = false

    var body: some View {
        let p = app.player
        let song = p.current
        ZStack {
            FluidBackground(palette: palette, playing: p.isPlaying, animating: settled)
                .animation(.easeInOut(duration: 1.2), value: palette)

            VStack(spacing: 0) {
                topBar(song)
                pager(song)

                titleRow(song)
                SeekBar()
                    .padding(.horizontal, 24)
                controls
                bottomRow
            }
            .padding(insets)
            .foregroundStyle(.white)
            // 这一页各行高度固定，字号放大到这里为止，再大会叠在一起
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
        // 首页那层的提示会被播放页挡住，这里再显示一份
        .overlay(alignment: .bottom) {
            if let t = app.toast {
                ToastView(text: t).padding(.bottom, insets.bottom + 60).transition(.opacity).allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: app.toast)
        .coordinateSpace(.named("playerPage"))
        .onChange(of: page, initial: true) { _, v in app.transition.onLyrics = v == 1 }
        .onAppear {
            // 取色在切歌时就做好了，打开时直接用，不在动画过程中再算再渐变
            palette = app.settings.coverTheme ? (PaletteCache.get(song?.coverUrl) ?? .default) : .default
        }
        .task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            settled = true
            #if DEBUG
            if DebugHarness.screen == "queue" { queueSheet = true }
            if DebugHarness.screen == "lyrics" { withAnimation { page = 1 } }
            #endif
        }
        .task(id: song?.key) {
            guard app.settings.coverTheme, let song else { palette = .default; return }
            if let c = PaletteCache.get(song.coverUrl) { palette = c; return }
            let pal = await PaletteCache.load(song.coverUrl)
            // 又切歌了：这份颜色作废
            if !Task.isCancelled { palette = pal ?? .default }
        }
        .sheet(item: $qualitySong) { s in
            NavigationStack { QualityView(song: s) }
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
                Button { app.nowPlayingOpen = false } label: { Image(systemName: "chevron.down").font(.title3.weight(.semibold)).frame(width: 44, height: 44) }
                    .accessibilityLabel("收起播放页")
                Spacer()
                VStack(spacing: 2) {
                    Text(sourceLine(song)).font(.footnote).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                    HStack(spacing: 10) {
                        ForEach(Array(["封面", "歌词"].enumerated()), id: \.offset) { i, label in
                            Button { withAnimation { page = i } } label: {
                                Text(label).font(.caption.weight(page == i ? .bold : .regular))
                                    .foregroundStyle(.white.opacity(page == i ? 1 : 0.45))
                            }
                            .accessibilityAddTraits(page == i ? .isSelected : [])
                        }
                    }
                }
                Spacer()
                moreMenu(song)
            }
            .padding(.horizontal, 8)
        }
    }

    /// 系统原生菜单，排法参照“音乐”App 播放页的“更多”：
    /// 顶上一排三个快捷按钮，下面按用途分组，音质 / 定时 / 倍速 / 歌词收进子菜单并显示当前值。
    private func moreMenu(_ song: Song?) -> some View {
        Menu {
            if let song {
                let downloaded = app.downloads.keys.contains(song.key)
                ControlGroup {
                    Button { playlistSheet = true } label: { Label("加入歌单", systemImage: "plus") }
                    if song.isLocal {
                        Button { qualitySong = song } label: { Label("音质分析", systemImage: "waveform") }
                    } else {
                        Button { if !downloaded { app.download([song]) } } label: {
                            Label(downloaded ? "已下载" : "下载", systemImage: downloaded ? "checkmark.circle" : "arrow.down.circle")
                        }
                        .disabled(downloaded)
                    }
                    Button { shareSheet = true } label: { Label("歌词卡片", systemImage: "square.and.arrow.up") }
                        .disabled(!lyricsReady)
                }
                .controlGroupStyle(.compactMenu)

                Section {
                    if !song.isLocal {
                        Picker(selection: qualityBinding(song)) {
                            ForEach(qualities(song).reversed(), id: \.key) { Text($0.label).tag($0.key) }
                        } label: {
                            Label("音质", systemImage: "music.note")
                        }
                        .pickerStyle(.menu)
                    }
                    Picker(selection: Binding(get: { app.player.speed }, set: { app.player.setSpeed($0) })) {
                        ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { Text(String(format: "%g×", $0)).tag($0) }
                    } label: {
                        Label("播放速度", systemImage: "gauge.with.dots.needle.33percent")
                    }
                    .pickerStyle(.menu)
                    Menu {
                        SleepMenuItems()
                    } label: {
                        Label("睡眠定时", systemImage: "moon.zzz")
                        if let s = SleepMenuItems.status(app) { Text(s) }
                    }
                }

                Section {
                    Menu {
                        Toggle(isOn: Binding(get: { app.settings.showTranslation }, set: { app.settings.showTranslation = $0 })) {
                            Label("显示翻译", systemImage: "character.book.closed")
                        }
                        Toggle(isOn: Binding(get: { app.settings.showRoma }, set: { app.settings.showRoma = $0 })) {
                            Label("显示罗马音", systemImage: "textformat")
                        }
                        Divider()
                        Button { offsetSheet = true } label: { Label("时间校准", systemImage: "clock.arrow.2.circlepath") }
                        Button { app.reloadLyrics() } label: { Label("重新查找", systemImage: "arrow.clockwise") }
                    } label: {
                        Label("歌词", systemImage: "quote.bubble")
                    }
                    Button { effectsSheet = true } label: {
                        Label("音效与均衡器", systemImage: "slider.vertical.3")
                        if app.dsp.settings.enabled { Text("已开启") }
                    }
                    if !song.isLocal, downloaded {
                        Button { qualitySong = song } label: { Label("音质分析", systemImage: "waveform") }
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis").font(.title3).frame(width: 44, height: 44)
        }
        .accessibilityLabel("更多")
    }

    /// 顶部小字：来源；换源播放时注明实际用的哪个平台
    private func sourceLine(_ song: Song?) -> String {
        guard let song else { return "" }
        let base = app.player.fmActive ? "私人 FM" : song.source.label
        if let alt = app.altSource[song.key] { return "\(base) · 来自\(alt.label)" }
        return base
    }

    private var lyricsReady: Bool {
        if case .ready = app.lyrics { return true }
        return false
    }

    private func qualities(_ song: Song) -> [(key: String, label: String)] {
        switch song.source {
        case .qq: return app.qq.qualities.map { ($0.key, $0.label) }
        case .bili: return app.bili.qualities.map { ($0.key, $0.label) }
        default: return app.netease.qualities.map { ($0.key, $0.label) }
        }
    }

    /// 换音质：改设置，没下载过的歌从当前位置用新音质重新加载
    private func qualityBinding(_ song: Song) -> Binding<String> {
        Binding(get: { app.settings.quality(for: song.source) }, set: { q in
            switch song.source {
            case .qq: app.settings.qqQuality = q
            case .bili: app.settings.biliQuality = q
            default: app.settings.neteaseQuality = q
            }
            if app.downloads.fileFor(song.key) == nil { app.player.reloadCurrent() }
        })
    }

    /// 封面 / 歌词左右翻页。
    /// 不用 TabView(.page)：它在内容变化时（歌词加载好、切歌）会把整页淡出再淡入，封面会灰一下。
    private func pager(_ song: Song?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                coverPage(song)
                    .containerRelativeFrame(.horizontal)
                    .id(0)
                Group {
                    if settled || page == 1 { LyricsPane(visible: page == 1) } else { Color.clear }
                }
                .padding(.horizontal, 20)
                .containerRelativeFrame(.horizontal)
                .id(1)
            }
            .scrollTargetLayout()
        }
        // 封面的影子会伸出这一块，不裁掉
        .scrollClipDisabled()
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: Binding<Int?>(get: { page }, set: { if let v = $0 { page = v } }))
        .frame(maxHeight: .infinity)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("playerPage")) } action: { app.transition.pager = $0 }
    }

    private func coverPage(_ song: Song?) -> some View {
        VStack(spacing: 24) {
            Spacer(minLength: 24)
            CrossfadeCover(url: song?.coverUrl)
                .aspectRatio(1, contentMode: .fit)
                // 展开、收起时封面由动画里的那张代替
                .opacity(app.transition.flying ? 0 : 1)
                .background { CoverShadow(visible: app.transition.shadow) }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("playerPage")) } action: { r in
                    // 翻到歌词页时封面在屏幕外，那个位置不要
                    if r.minX >= 0 { app.transition.cover = r }
                }
                // 封面上不要任何隐式动画（换歌时别处的动画事务不会带到这里）
                .transaction { $0.animation = nil }
                .onTapGesture { withAnimation { page = 1 } }
            CoverLyricLine()
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 56)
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
                    if let a = song?.album, !a.isEmpty, a != song?.artist {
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
                        .accessibilityLabel("不喜欢")
                }
                let liked = app.isLiked(song)
                Button { app.toggleLike(song) } label: {
                    Image(systemName: liked ? "heart.fill" : "heart").font(.title3)
                        .foregroundStyle(liked ? Color(red: 1, green: 0.35, blue: 0.43) : .white)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(liked ? "取消喜欢" : "喜欢")
                if song.source == .netease {
                    Button { commentsSheet = true } label: { Image(systemName: "bubble.left").font(.title3).frame(width: 44, height: 44) }
                        .accessibilityLabel("评论")
                }
            }
        }
        .frame(height: 60)
        .padding(.leading, 24)
        .padding(.trailing, 12)
    }

    private var controls: some View {
        let p = app.player
        return HStack {
            Button { p.toggleShuffle() } label: {
                Image(systemName: "shuffle").font(.title3).foregroundStyle(p.shuffle ? palette.accent : .white.opacity(0.6)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("随机播放")
            .accessibilityValue(p.shuffle ? "开" : "关")
            Spacer()
            Button { p.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 30)).frame(width: 56, height: 56) }
                .buttonStyle(BouncyStyle(scale: 0.85))
                .accessibilityLabel("上一首")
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
            .accessibilityLabel(p.isPlaying ? "暂停" : "播放")
            Spacer()
            Button { p.next() } label: { Image(systemName: "forward.fill").font(.system(size: 30)).frame(width: 56, height: 56) }
                .buttonStyle(BouncyStyle(scale: 0.85))
                .accessibilityLabel("下一首")
                .disabled(!p.hasNext)
                .opacity(p.hasNext ? 1 : 0.4)
            Spacer()
            Button { p.cycleRepeat() } label: {
                Image(systemName: p.repeatMode == .one ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(p.repeatMode != .off ? palette.accent : .white.opacity(0.6)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("循环播放")
            .accessibilityValue(p.repeatMode == .off ? "关" : p.repeatMode == .one ? "单曲" : "列表")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var bottomRow: some View {
        HStack {
            // 点开选时间；定时中图标变色，旁边显示还剩多久
            Menu {
                SleepMenuItems()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: app.sleepActive ? "moon.zzz.fill" : "moon.zzz")
                    if app.sleepActive {
                        TimelineView(.periodic(from: .now, by: 20)) { _ in
                            Text(SleepMenuItems.status(app) ?? "").font(.caption.monospacedDigit())
                        }
                    }
                }
                .foregroundStyle(app.sleepActive ? palette.accent : .white.opacity(0.6))
                .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("睡眠定时")
            // 三格等宽：左边出现剩余时间、中间出现设备名时，隔空播放图标始终在正中
            .frame(maxWidth: .infinity, alignment: .leading)

            let output = app.player.outputName
            HStack(spacing: 6) {
                Image(systemName: "airplayaudio")
                if let output { Text(output).font(.caption).lineLimit(1) }
            }
            .foregroundStyle(output == nil ? .white.opacity(0.6) : palette.accent)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityHidden(true)
            // 系统的选择按钮透明地盖在上面，点的是它
            .overlay { RoutePicker() }
            .frame(maxWidth: .infinity)

            Button { queueSheet = true } label: {
                Image(systemName: "list.bullet").foregroundStyle(.white.opacity(0.8)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("播放队列")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

/// 系统的隔空播放选择按钮。图标由外面画（要和两边的图标一样大小、一样颜色），这里只负责点按。
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .clear
        v.activeTintColor = .clear
        v.backgroundColor = .clear
        v.prioritizesVideoDevices = false
        return v
    }

    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}

extension Song: Identifiable {}

/// 播放页的大封面：切歌时旧封面留着，新封面加载好后直接换上，不经过灰色占位，也不加动画。
private struct CrossfadeCover: View {
    var url: String?
    @State private var shown: (url: String?, image: UIImage?)

    init(url: String?) {
        self.url = url
        _shown = State(initialValue: (url, ImageLoader.shared.anyCached(url)))
    }

    var body: some View {
        Color.white.opacity(0.08)
            .overlay {
                if let img = shown.image {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note").font(.system(size: 60)).foregroundStyle(.white.opacity(0.3))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .task(id: url) {
                var t = Transaction()
                t.disablesAnimations = true
                if let big = ImageLoader.shared.cached(url, size: 600) {
                    withTransaction(t) { shown = (url, big) }
                    return
                }
                // 大图没好：先用列表里已缓存的小图（有点糊），不留着上一首的封面
                if url != shown.url {
                    let small = ImageLoader.shared.anyCached(url)
                    withTransaction(t) { shown = (url, small ?? shown.image) }
                }
                let img = await ImageLoader.shared.image(url, size: 600)
                guard !Task.isCancelled, let img else { return }
                withTransaction(t) { shown = (url, img) }
            }
    }
}

/// 睡眠定时的菜单项（播放页左下角和“更多”里共用）。
struct SleepMenuItems: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Section {
            ForEach([15, 30, 45, 60, 90], id: \.self) { m in
                Button("\(m) 分钟") { app.setSleepTimer(minutes: m) }
            }
            Button { app.sleepAfterCurrentSong() } label: {
                Label("播完当前歌曲", systemImage: app.player.stopAfterCurrent && app.sleepAt == nil ? "checkmark" : "music.note")
            }
        }
        Section {
            Toggle("等歌曲播完再停", isOn: Binding(get: { app.sleepFinishSong }, set: { app.sleepFinishSong = $0 }))
        }
        if app.sleepActive {
            Section {
                Button("关闭定时", role: .destructive) { app.setSleepTimer(minutes: 0) }
            }
        }
    }

    /// “23 分钟”“这首放完”之类的状态文字；没开定时返回 nil。
    @MainActor static func status(_ app: AppModel) -> String? {
        if let at = app.sleepAt {
            let m = max(1, Int(at.timeIntervalSinceNow / 60) + 1)
            return "\(m) 分钟"
        }
        return app.player.stopAfterCurrent ? "本曲结束" : nil
    }
}

/// 封面取色结果按封面地址缓存。切歌时就算好，播放页打开时同步取。
@MainActor
enum PaletteCache {
    private static var map: [String: CoverPalette] = [:]

    static func get(_ url: String?) -> CoverPalette? {
        guard let url else { return nil }
        return map[url]
    }

    static func load(_ url: String?) async -> CoverPalette? {
        guard let url else { return nil }
        if let c = map[url] { return c }
        // 600 和系统锁屏封面同一份缓存，播放页的大封面也就顺带预载了
        guard let img = await ImageLoader.shared.image(url, size: 600) else { return nil }
        let pal = await Task.detached { CoverPalette.from(img) }.value
        if map.count > 200 { map.removeAll() }
        map[url] = pal
        return pal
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
                    // 实际拿到的音质（读音频轨道得出，不是设置里选的）
                    if let q = p.qualityTag {
                        HStack(spacing: 3) {
                            if q == "无损" || q == "Hi-Res" { Image(systemName: "waveform").font(.system(size: 9, weight: .bold)) }
                            Text(q).font(.system(size: 11, weight: .semibold))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.14), in: Capsule())
                        .foregroundStyle(.white.opacity(0.85))
                    }
                    Spacer()
                    Text(formatDuration(p.durationMs))
                }
                // 固定高度：音质标签出现 / 消失时整页布局不能动，否则封面会跟着缩放
                .frame(height: 20)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.7))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("播放进度")
            .accessibilityValue("\(formatDuration(Int64(frac * dur)))，共 \(formatDuration(p.durationMs))")
            .accessibilityAdjustableAction { d in
                p.seek(to: min(Int64(dur), max(0, p.positionMs + (d == .increment ? 15_000 : -15_000))))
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
                let i = LrcParser.activeIndex(lines, app.player.positionMs + app.lyricDelta)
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
    @State private var confirmClear = false

    var body: some View {
        let p = app.player
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                ForEach(Array(p.queue.enumerated()), id: \.element.key) { i, s in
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
            // 打开就停在正在放的那首
            .onAppear { if let k = p.current?.key { proxy.scrollTo(k, anchor: .top) } }
            }
            .navigationTitle("播放队列 · \(p.queue.count) 首")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("清空") { confirmClear = true }.disabled(p.queue.count < 2) }
                ToolbarItem(placement: .topBarTrailing) { EditButton() }
            }
            .confirmationDialog("清空播放队列？正在播放的歌会保留。", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) { p.clearQueue() }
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
            Text("唱到哪一句，就长按哪一句，选“正在唱这一句”。").font(.footnote).foregroundStyle(.secondary)
            Spacer()
        }
        .padding()
        .presentationDetents([.height(300)])
    }
}
