import SwiftUI

/// 播放页右上角的“更多”：从底部弹出的半屏面板，和安卓版 PlayerMoreSheet 同样的排布。
/// 顶部歌曲信息，中间两排圆形图标按钮，下面一排歌词开关；音质、定时、倍速在面板里滑到二级页。
struct PlayerMoreSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var song: Song
    var onAddToPlaylist: () -> Void
    var onOffset: () -> Void
    var onEffects: () -> Void
    var onShareLyric: () -> Void
    var onAnalyze: () -> Void

    enum Page { case main, quality, sleep, speed }
    @State private var page: Page = .main

    var body: some View {
        ZStack {
            switch page {
            case .main: main.transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity)))
            case .quality: sub("音质") { qualityList }.transition(sub)
            case .sleep: sub("睡眠定时") { sleepList }.transition(sub)
            case .speed: sub("播放速度") { speedList }.transition(sub)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.9), value: page)
        .padding(.top, 20)
        .presentationDetents([.height(page == .main ? 360 : 420)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
    }

    private var sub: AnyTransition {
        .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .trailing).combined(with: .opacity))
    }

    private func run(_ action: @escaping () -> Void) {
        dismiss()
        // 等面板收起再弹下一个，避免两个 sheet 抢着出现
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: action)
    }

    // MARK: 主页面

    private struct Tile: Identifiable {
        let id: String
        let icon: String
        var active = false
        let action: () -> Void
    }

    private var tiles: [Tile] {
        var t: [Tile] = []
        t.append(Tile(id: "收藏", icon: "text.badge.plus") { run(onAddToPlaylist) })
        if !song.isLocal {
            if app.downloads.keys.contains(song.key) {
                t.append(Tile(id: "已下载", icon: "checkmark.circle", active: true) {})
            } else {
                t.append(Tile(id: "下载", icon: "arrow.down.circle") { app.download([song]); dismiss() })
            }
        }
        if song.isLocal || app.downloads.keys.contains(song.key) {
            t.append(Tile(id: "音质分析", icon: "waveform.badge.magnifyingglass") { run(onAnalyze) })
        }
        if case .ready = app.lyrics {
            t.append(Tile(id: "歌词卡片", icon: "square.and.arrow.up") { run(onShareLyric) })
        }
        if !song.isLocal { t.append(Tile(id: qualityLabel, icon: "slider.horizontal.3") { page = .quality }) }
        t.append(Tile(id: sleepLabel, icon: "moon.zzz", active: app.sleepAt != nil) { page = .sleep })
        t.append(Tile(id: speedLabel, icon: "gauge.with.dots.needle.67percent", active: app.player.speed != 1) { page = .speed })
        t.append(Tile(id: "音效", icon: "slider.vertical.3", active: app.dsp.settings.enabled) { run(onEffects) })
        return t
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Artwork(song: song, size: 44, cornerRadius: 8).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(song.artist.isBlank ? "未知歌手" : song.artistText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 20)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 4), spacing: 8) {
                ForEach(tiles) { t in
                    Button(action: t.action) {
                        VStack(spacing: 6) {
                            Image(systemName: t.icon)
                                .font(.system(size: 19, weight: .medium))
                                .frame(width: 50, height: 50)
                                .foregroundStyle(t.active ? Color.white : Color.primary)
                                .background(t.active ? Color.accentColor : Color(.tertiarySystemFill), in: Circle())
                            Text(t.id).font(.caption).foregroundStyle(.primary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(BouncyStyle(scale: 0.9))
                }
            }
            .padding(.horizontal, 8)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("翻译", "character.book.closed", on: app.settings.showTranslation) { app.settings.showTranslation.toggle() }
                    chip("罗马音", "textformat", on: app.settings.showRoma) { app.settings.showRoma.toggle() }
                    chip("校准", "clock.arrow.2.circlepath", on: nil) { run(onOffset) }
                    chip("重找歌词", "arrow.clockwise", on: nil) { app.reloadLyrics(); dismiss() }
                }
                .padding(.horizontal, 20)
            }
            Spacer(minLength: 0)
        }
    }

    /// 歌词开关：on 为 nil 是普通按钮，否则是可切换的筛选片。
    private func chip(_ title: String, _ icon: String, on: Bool?, action: @escaping () -> Void) -> some View {
        let selected = on == true
        return Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: selected ? "checkmark" : icon).font(.caption.weight(.semibold))
                Text(title).font(.subheadline)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .foregroundStyle(selected ? Color.accentColor : .primary)
            .background(selected ? Color.accentColor.opacity(0.15) : .clear, in: Capsule())
            .overlay(Capsule().stroke(selected ? .clear : Color(.separator), lineWidth: 1))
        }
        .buttonStyle(BouncyStyle(scale: 0.94))
    }

    // MARK: 二级页

    private func sub<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Button { page = .main } label: {
                    Image(systemName: "chevron.left").font(.body.weight(.semibold)).frame(width: 44, height: 44)
                }
                .foregroundStyle(.primary)
                Text(title).font(.headline)
            }
            .padding(.horizontal, 8)
            ScrollView { VStack(spacing: 0) { content() } }
            Spacer(minLength: 0)
        }
    }

    private func option(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(label)
                Spacer()
                if selected { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.accentColor) }
            }
            .padding(.horizontal, 24)
            .frame(height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .foregroundStyle(.primary)
    }

    private var qualities: [(key: String, label: String)] {
        switch song.source {
        case .qq: return app.qq.qualities.map { ($0.key, $0.label) }
        case .bili: return app.bili.qualities.map { ($0.key, $0.label) }
        default: return app.netease.qualities.map { ($0.key, $0.label) }
        }
    }

    private var currentQuality: String { app.settings.quality(for: song.source) }

    private var qualityLabel: String {
        qualities.first { $0.key == currentQuality }?.label ?? "音质"
    }

    private var qualityList: some View {
        ForEach(qualities.reversed(), id: \.key) { q in
            option(q.label, selected: q.key == currentQuality) {
                switch song.source {
                case .qq: app.settings.qqQuality = q.key
                case .bili: app.settings.biliQuality = q.key
                default: app.settings.neteaseQuality = q.key
                }
                if app.downloads.fileFor(song.key) == nil { app.player.reloadCurrent() }
                page = .main
            }
        }
    }

    private var sleepLabel: String {
        guard let at = app.sleepAt else { return "定时" }
        return "\(max(1, Int(at.timeIntervalSinceNow / 60) + 1)) 分钟"
    }

    private var sleepList: some View {
        Group {
            ForEach([15, 30, 45, 60, 90], id: \.self) { m in
                option("\(m) 分钟后暂停", selected: false) { app.setSleepTimer(minutes: m); dismiss() }
            }
            if app.sleepAt != nil {
                option("关闭定时", selected: false) { app.setSleepTimer(minutes: 0); page = .main }
            }
        }
    }

    private var speedLabel: String {
        let s = app.player.speed
        return s == 1 ? "倍速" : String(format: "%g×", s)
    }

    private var speedList: some View {
        ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { s in
            option(String(format: "%g×", s) + (s == 1 ? "（正常）" : ""), selected: Float(s) == app.player.speed) {
                app.player.setSpeed(Float(s))
                page = .main
            }
        }
    }
}
