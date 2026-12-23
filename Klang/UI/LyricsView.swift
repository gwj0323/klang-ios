import SwiftUI

@MainActor private var lyricFont: Font {
    Font.system(size: [22, 26, 31][min(2, max(0, Settings.shared.lyricSize))], weight: .bold)
}

/// 平滑后的当前句下标：句子只往前走；只有进度明显倒退（拖动、上一首）时才回到前面的句子，
/// 避免卡在换句边界时两句之间来回跳。
final class StableLineIndex {
    private var idx = -1
    // 不能用 Int64.min：下面的 maxPos - 1000 会整数溢出直接崩溃
    private var maxPos: Int64 = -1_000_000_000

    func update(_ raw: Int, _ pos: Int64) -> Int {
        let rewound = pos < maxPos - 1000
        if raw >= idx || rewound {
            idx = raw
            if rewound { maxPos = pos }
        }
        if pos > maxPos { maxPos = pos }
        return idx
    }
}

/// 歌词页：当前句居中偏上、自动滚动；手动滑动后 3 秒内不跟随；点一句跳过去，长按出菜单（对齐、拷贝）。
struct LyricsPane: View {
    @Environment(AppModel.self) private var app
    /// 停在封面页时歌词页看不见：放慢刷新省电，只保持当前句大致对得上
    var visible = true

    var body: some View {
        switch app.lyrics {
        case .ready(let lines):
            SyncedLyrics(lines: lines, visible: visible)
        case .loading:
            Text("正在查找歌词…").font(.headline).foregroundStyle(.white.opacity(0.7)).frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            Text("暂无歌词").font(.headline).foregroundStyle(.white.opacity(0.7)).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct SyncedLyrics: View {
    @Environment(AppModel.self) private var app
    var lines: [LyricLine]
    var visible: Bool
    @State private var stable = StableLineIndex()
    @State private var userScrollAt = Date.distantPast
    @State private var active = -1

    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    // 不用 LazyVStack：滚动动画中途补新行时，它会有一帧位置算错，整页抽一下
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: geo.size.height * 0.3)
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                            // 离得远的行样子都一样，距离封顶后换句时它们不用重画
                            LyricRow(line: line, distance: active < 0 ? 3 : min(4, abs(i - active)), visible: visible)
                                .id(i)
                                .onTapGesture { app.player.seek(to: max(0, line.timeMs - app.lyricDelta)) }
                                // 长按只弹菜单，不直接改时间：按住歌词时很容易误触
                                .contextMenu {
                                    Button { app.alignLyricLine(line) } label: { Label("正在唱这一句", systemImage: "text.line.first.and.arrowtriangle.forward") }
                                    Button { UIPasteboard.general.string = line.text } label: { Label("拷贝", systemImage: "doc.on.doc") }
                                }
                        }
                        Color.clear.frame(height: geo.size.height * 0.7)
                    }
                }
                .modifier(OnUserScroll { userScrollAt = Date() })
                .mask(
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.06),
                        .init(color: .black, location: 0.9),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                )
                .onChange(of: active) { _, a in
                    guard a >= 0 else { return }
                    let since = Date().timeIntervalSince(userScrollAt)
                    Task { @MainActor in
                        if since < 3 {
                            try? await Task.sleep(nanoseconds: UInt64((3 - since) * 1_000_000_000))
                            if active != a { return }
                        }
                        withAnimation(.spring(response: 0.55, dampingFraction: 0.9)) {
                            proxy.scrollTo(a, anchor: UnitPoint(x: 0, y: 0.3))
                        }
                    }
                }
                .onAppear { if active >= 0 { proxy.scrollTo(active, anchor: UnitPoint(x: 0, y: 0.3)) } }
            }
        }
        // 只用来判断唱到哪一句，每秒 30 次足够；逐字点亮在当前句自己那里刷新。暂停时更慢，省电
        .background(
            TimelineView(.animation(minimumInterval: !visible ? 0.5 : app.player.isPlaying ? 1 / 30 : 0.2)) { ctx in
                Color.clear.onChange(of: ctx.date) { _, _ in
                    let pos = app.player.positionMs + app.lyricDelta
                    let a = stable.update(LrcParser.activeIndex(lines, pos), pos)
                    if a != active { active = a }
                }
            }
        )
    }
}

/// 用户手动滚动时通知。iOS 18 起读滚动状态，不另加拖动手势：加了会抢走左右翻页，划不回封面。
private struct OnUserScroll: ViewModifier {
    var action: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { old, new in
                if new == .interacting || old == .interacting || old == .decelerating { action() }
            }
        } else {
            content.simultaneousGesture(DragGesture().onChanged { _ in action() })
        }
    }
}

private struct LyricRow: View {
    @Environment(AppModel.self) private var app
    var line: LyricLine
    /// 和当前句隔几行，0 = 当前句
    var distance: Int
    var visible: Bool

    var body: some View {
        let isActive = distance == 0
        VStack(alignment: .leading, spacing: 4) {
            if let words = line.words, !words.isEmpty, isActive {
                TimelineView(.animation(minimumInterval: !visible ? 0.5 : app.player.isPlaying ? 1 / 60 : 0.2)) { _ in
                    KaraokeLine(words: words, positionMs: app.player.positionMs + app.lyricDelta)
                }
            } else {
                Text(line.text).font(lyricFont).foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if app.settings.showTranslation, let t = line.translation {
                Text(t).font(.body).foregroundStyle(.white.opacity(0.85))
            }
            if app.settings.showRoma, let r = line.roma {
                Text(r).font(.subheadline).foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .scaleEffect(isActive ? 1 : 0.94, anchor: .leading)
        .opacity(isActive ? 1 : distance == 1 ? 0.5 : 0.32)
        .blur(radius: isActive ? 0 : CGFloat(distance) * 0.4)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: isActive)
        .contentShape(Rectangle())
    }
}

/// 逐字歌词的一行：每个字先画暗色底，再按演唱进度从左到右点亮（交界处柔和渐变）；
/// 唱到的字轻轻上浮；拖长音的字演唱时带一点辉光。
struct KaraokeLine: View {
    var words: [LyricWord]
    var positionMs: Int64

    var body: some View {
        FlowLayout(spacing: 0, lineSpacing: 2) {
            ForEach(Array(words.enumerated()), id: \.offset) { _, w in
                WordView(word: w, positionMs: positionMs)
            }
        }
    }
}

private struct WordView: View {
    var word: LyricWord
    var positionMs: Int64

    var body: some View {
        let dur = max(1, word.endMs - word.startMs)
        let prog = min(1, max(0, Double(positionMs - word.startMs) / Double(dur)))
        let lift = -2.5 * easeOutCubic(prog / 0.6)
        let longNote = dur >= 1000 && word.text.trimmingCharacters(in: .whitespaces).count <= 4
        let glow = longNote && positionMs >= word.startMs && positionMs < word.endMs ? sin(.pi * prog) : 0
        Text(word.text)
            .font(lyricFont)
            .foregroundStyle(.white.opacity(0.38))
            .overlay(alignment: .leading) {
                Text(word.text)
                    .font(lyricFont)
                    .foregroundStyle(.white)
                    .shadow(color: .white.opacity(0.55 * glow), radius: 8 * glow)
                    .mask {
                        GeometryReader { g in
                            let fade = min(1, 14 / max(1, g.size.width))
                            let edge = -fade / 2 + (1 + fade) * prog
                            LinearGradient(stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black, location: max(0, min(1, edge - fade / 2))),
                                .init(color: .clear, location: max(0, min(1, edge + fade / 2))),
                                .init(color: .clear, location: 1),
                            ], startPoint: .leading, endPoint: .trailing)
                        }
                    }
            }
            .offset(y: lift)
    }

    private func easeOutCubic(_ x: Double) -> Double {
        let t = 1 - min(1, max(0, x))
        return 1 - t * t * t
    }
}
