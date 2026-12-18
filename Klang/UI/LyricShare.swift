import SwiftUI
import Photos

/// 歌词卡片：选几句歌词，配上封面和歌名，生成图片分享或存到相册。对应安卓版 LyricShare。
struct LyricShareSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var song: Song
    var lines: [LyricLine]
    @State private var picked: Set<Int> = []
    @State private var cover: UIImage?
    @State private var palette = CoverPalette.default

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                card.padding(16)
                List {
                    Section("选择歌词（最多 6 句）") {
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                            if !l.text.isBlank {
                                Button {
                                    if picked.contains(i) { picked.remove(i) } else if picked.count < 6 { picked.insert(i) }
                                } label: {
                                    HStack {
                                        Text(l.text).foregroundStyle(.primary)
                                        Spacer()
                                        if picked.contains(i) { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle("歌词卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if let img = render() {
                        Menu {
                            ShareLink(item: Image(uiImage: img), preview: SharePreview(song.title, image: Image(uiImage: img))) {
                                Label("分享", systemImage: "square.and.arrow.up")
                            }
                            Button { save(img) } label: { Label("存到相册", systemImage: "square.and.arrow.down") }
                        } label: { Text("完成").bold() }
                    }
                }
            }
        }
        .task {
            let i = LrcParser.activeIndex(lines, app.player.positionMs + app.lyricOffset)
            if i >= 0 { picked = Set((i..<min(lines.count, i + 2)).filter { !lines[$0].text.isBlank }) }
            cover = await ImageLoader.shared.image(song.coverUrl, size: 300)
            if let cover { palette = await Task.detached { CoverPalette.from(cover) }.value }
        }
    }

    private var chosen: [LyricLine] { picked.sorted().map { lines[$0] } }

    private var card: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Group {
                    if let cover { Image(uiImage: cover).resizable().scaledToFill() } else { Color.white.opacity(0.15) }
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).font(.headline).lineLimit(1)
                    Text(song.artistText).font(.subheadline).opacity(0.75).lineLimit(1)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(chosen.enumerated()), id: \.offset) { _, l in
                    Text(l.text).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                    if let t = l.translation, app.settings.showTranslation {
                        Text(t).font(.subheadline).opacity(0.75)
                    }
                }
                if chosen.isEmpty { Text("在下面选几句歌词").font(.title3).opacity(0.5) }
            }
            Text("Klang").font(.caption.weight(.semibold)).opacity(0.5)
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(width: 320, alignment: .leading)
        .background(
            LinearGradient(colors: [palette.colors[1], palette.colors[2]], startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    @MainActor private func render() -> UIImage? {
        guard !chosen.isEmpty else { return nil }
        let r = ImageRenderer(content: card)
        r.scale = 3
        return r.uiImage
    }

    private func save(_ img: UIImage) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
            Task { @MainActor in app.showToast("已存到相册") }
        }
    }
}
