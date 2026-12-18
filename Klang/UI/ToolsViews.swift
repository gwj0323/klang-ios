import SwiftUI
import AVFoundation
import Charts

// MARK: - 音效

/// 音效与均衡器，对应安卓版 EffectsScreen。
struct EffectsView: View {
    @Environment(AppModel.self) private var app
    @State private var signal: [(String, String)] = []

    var body: some View {
        let s = app.dsp.settings
        Form {
            Section {
                Toggle(isOn: Binding(get: { s.enabled }, set: { v in app.dsp.update { $0.enabled = v } })) {
                    VStack(alignment: .leading) {
                        Text("启用音效").fontWeight(.semibold)
                        Text(s.enabled ? "已开启" : "已关闭，原声输出").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("均衡器") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(DspSettings.presets, id: \.0) { name, gains, reverb in
                            let selected = s.gainsDb == gains && abs(s.reverb - reverb) < 0.001
                            Button(name) { app.dsp.update { $0.gainsDb = gains; $0.reverb = reverb; $0.enabled = true } }
                                .buttonStyle(.bordered)
                                .tint(selected ? .accentColor : .gray)
                        }
                    }
                }
                ForEach(0..<5, id: \.self) { i in
                    slider("\(DspSettings.bandLabels[i]) Hz", value: s.gainsDb[i], range: -12...12,
                           text: String(format: "%@%.1f dB", s.gainsDb[i] > 0 ? "+" : "", s.gainsDb[i])) { v in
                        app.dsp.update { $0.gainsDb[i] = (v * 2).rounded() / 2 }
                    }
                }
            }
            Section("耳机补偿（AutoEq）") {
                Picker("耳机", selection: Binding(get: { s.headphone }, set: { id in app.dsp.update { $0.headphone = id; if id != "bypass" { $0.enabled = true } } })) {
                    ForEach(AutoEq.profiles) { p in
                        Text(p.id == "bypass" ? p.name : "\(p.name)（\(p.category)）").tag(p.id)
                    }
                }
                .pickerStyle(.navigationLink)
                Text(AutoEq.byId(s.headphone).description).font(.caption).foregroundStyle(.secondary)
            }
            Section("空间与氛围") {
                Picker("空间音频", selection: Binding(get: { s.spatial }, set: { m in app.dsp.update { $0.spatial = m } })) {
                    ForEach(SpatialMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if s.spatial != .off {
                    slider("声场宽度", value: s.spatialWidth, range: 0.8...2, text: String(format: "%.2f", s.spatialWidth)) { v in app.dsp.update { $0.spatialWidth = v } }
                    slider("高度感", value: s.spatialHeight, range: 0...1, text: "\(Int(s.spatialHeight * 100))%") { v in app.dsp.update { $0.spatialHeight = v } }
                }
                slider("人声 / 伴奏", value: s.vocalBalance, range: -1...1,
                       text: s.vocalBalance < -0.02 ? "伴奏 \(Int(-s.vocalBalance * 100))%" : s.vocalBalance > 0.02 ? "人声 \(Int(s.vocalBalance * 100))%" : "原声") { v in
                    app.dsp.update { $0.vocalBalance = abs(v) < 0.04 ? 0 : v }
                }
                slider("混响", value: s.reverb, range: 0...1, text: "\(Int(s.reverb * 100))%") { v in app.dsp.update { $0.reverb = v } }
                slider("黑胶质感", value: s.warmth, range: 0...1, text: "\(Int(s.warmth * 100))%") { v in app.dsp.update { $0.warmth = v } }
            }
            .disabled(!s.enabled)
            Section {
                ForEach(signal, id: \.0) { name, value in
                    HStack(alignment: .top) {
                        Text(name).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
                        Text(value)
                    }
                    .font(.subheadline)
                }
                HStack(alignment: .top) {
                    Text("音效").foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
                    Text(chain(s))
                }
                .font(.subheadline)
            } header: { Text("信号路径") } footer: {
                Text(!s.enabled && app.player.speed == 1 ? "原样输出" : "已处理")
            }
        }
        .navigationTitle("音效与均衡器")
        .task(id: app.player.current?.key) { signal = await signalPath() }
    }

    private func slider(_ label: String, value: Float, range: ClosedRange<Float>, text: String, onChange: @escaping (Float) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                Text(text).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { value }, set: onChange), in: range)
        }
    }

    private func chain(_ s: DspSettings) -> String {
        guard s.enabled else { return "已绕过" }
        var parts: [String] = []
        if s.headphone != "bypass" { parts.append("AutoEq") }
        if s.gainsDb.contains(where: { abs($0) > 0.01 }) { parts.append("均衡器") }
        if abs(s.vocalBalance) > 0.02 { parts.append("人声天平") }
        if s.spatial != .off { parts.append(s.spatial.label) }
        if s.reverb > 0.01 { parts.append("混响") }
        if s.warmth > 0.02 { parts.append("黑胶") }
        parts.append("软限幅")
        return parts.joined(separator: " → ")
    }

    private func signalPath() async -> [(String, String)] {
        var out: [(String, String)] = []
        if let asset = app.player.currentAsset,
           let track = try? await asset.loadTracks(withMediaType: .audio).first,
           let desc = (try? await track.load(.formatDescriptions))?.first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
            let rate = (try? await track.load(.estimatedDataRate)) ?? 0
            var src = [QualityAnalyzer.fourCC(asbd.mFormatID), String(format: "%.1f kHz", asbd.mSampleRate / 1000), "\(asbd.mChannelsPerFrame) 声道"]
            if asbd.mBitsPerChannel > 0 { src.append("\(asbd.mBitsPerChannel) bit") }
            if rate > 0 { src.append("\(Int(rate / 1000)) kbps") }
            out.append(("源文件", src.joined(separator: " · ")))
        } else {
            out.append(("源文件", "—"))
        }
        let speed = app.player.speed
        out.append(("变速", speed == 1 ? "无" : String(format: "%.2f×（不变调）", speed)))
        let session = AVAudioSession.sharedInstance()
        out.append(("输出", String(format: "%.1f kHz", session.sampleRate / 1000)))
        out.append(("设备", session.currentRoute.outputs.map(\.portName).joined(separator: "、")))
        return out
    }
}

// MARK: - 听歌统计

enum StatsRange: String, CaseIterable {
    case week = "本周", month = "本月", year = "今年", all = "全部"
}

/// 听歌统计，对应安卓版 StatsScreen。
struct StatsView: View {
    @Environment(AppModel.self) private var app
    @State private var range: StatsRange = .week
    @State private var records: [PlayRecord]?

    var body: some View {
        List {
            Picker("范围", selection: $range) {
                ForEach(StatsRange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden)

            if let records {
                let (from, to) = bounds(range)
                let r = ListeningReport.build(records, from: from, to: to)
                if r.isEmpty {
                    Text("这段时间还没有收听记录。听满 5 秒的歌会记在这里，只保存在本机。")
                        .foregroundStyle(.secondary).listRowSeparator(.hidden)
                } else {
                    content(r)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .listStyle(.plain)
        .navigationTitle("听歌统计")
        .task { records = await app.history.all() }
    }

    @ViewBuilder
    private func content(_ r: ListeningReport) -> some View {
        Section {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                stat(hours(r.seconds), "收听时长")
                stat("\(r.plays)", "播放次数")
                stat("\(r.songs)", "首歌")
                stat("\(r.artists)", "位歌手")
                stat("\(r.activeDays)", "天在听")
                stat("\(r.newSongs)", "首新歌")
            }
            .padding(.vertical, 4)
        }
        .listRowSeparator(.hidden)

        Section("一天里什么时候在听") {
            Chart {
                ForEach(0..<24, id: \.self) { h in
                    BarMark(x: .value("时", h), y: .value("分钟", r.hours[h] / 60))
                        .foregroundStyle(Color.accentColor.gradient)
                }
            }
            .chartXAxis { AxisMarks(values: [0, 6, 12, 18, 23]) { v in AxisValueLabel { Text("\(v.as(Int.self) ?? 0)时") } } }
            .frame(height: 140)
            let peak = r.peakHour()
            if peak >= 0 {
                Text("最常在 \(peak):00–\((peak + 3) % 24):00 听歌").font(.footnote).foregroundStyle(.secondary)
            }
        }

        if let (day, sec) = r.busiestDay {
            Section {
                Text("听得最多的一天是 \(day.formatted(.dateTime.month().day()))，听了 \(hours(sec))。").font(.subheadline)
                if let (at, song) = r.lateNight {
                    Text("最晚的一次是 \(at.formatted(.dateTime.hour().minute()))，在听《\(song.title)》。").font(.subheadline)
                }
            }
        }

        Section("最常听的歌") {
            ForEach(Array(r.topSongs.enumerated()), id: \.offset) { i, item in
                let (song, plays, sec) = item
                HStack(spacing: 12) {
                    Text("\(i + 1)").font(.subheadline.bold().monospacedDigit()).foregroundStyle(i < 3 ? Color.accentColor : .secondary).frame(width: 22)
                    Artwork(song: song, size: 44, cornerRadius: 6).frame(width: 44, height: 44)
                    VStack(alignment: .leading) {
                        Text(song.title).lineLimit(1)
                        Text(song.artistText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text("\(plays) 次").font(.caption)
                        Text(hours(sec)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { app.play(r.topSongs.map(\.0), i) }
            }
        }
        Section("最常听的歌手") {
            ForEach(Array(r.topArtists.enumerated()), id: \.offset) { i, item in
                HStack {
                    Text("\(i + 1)").font(.subheadline.bold().monospacedDigit()).foregroundStyle(.secondary).frame(width: 22)
                    Text(item.0).lineLimit(1)
                    Spacer()
                    Text("\(item.1) 次 · \(hours(item.2))").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func hours(_ sec: Int64) -> String {
        sec >= 3600 ? String(format: "%.1f 小时", Double(sec) / 3600) : "\(max(1, sec / 60)) 分钟"
    }

    private func bounds(_ r: StatsRange) -> (Date, Date) {
        let cal = Calendar.current
        let now = Date()
        switch r {
        case .week: return (cal.dateInterval(of: .weekOfYear, for: now)?.start ?? now, .distantFuture)
        case .month: return (cal.dateInterval(of: .month, for: now)?.start ?? now, .distantFuture)
        case .year: return (cal.dateInterval(of: .year, for: now)?.start ?? now, .distantFuture)
        case .all: return (.distantPast, .distantFuture)
        }
    }
}

// MARK: - 音质检测

/// 无损真伪检测：频谱图 + 结论。只对本地文件和已下载的歌可用。
struct QualityView: View {
    @Environment(AppModel.self) private var app
    var song: Song
    @State private var result: Load<AuthResult> = .loading

    var body: some View {
        List {
            HStack(spacing: 12) {
                Artwork(song: song, size: 52, cornerRadius: 8).frame(width: 52, height: 52)
                VStack(alignment: .leading) {
                    Text(song.title).font(.headline).lineLimit(1)
                    Text(song.artistText).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            switch result {
            case .done(let r):
                Section {
                    Label(r.verdictText, systemImage: r.verdict == "ok" ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(r.verdict == "ok" ? .green : .orange)
                        .font(.headline)
                    LabeledContent("格式", value: r.codec)
                    LabeledContent("采样率", value: String(format: "%.1f kHz", Double(r.sampleRate) / 1000))
                    LabeledContent("标称位深", value: "\(r.claimedBits) bit")
                    LabeledContent("实际位深", value: "\(r.effectiveBits) bit")
                    if r.cutoffHz > 0 { LabeledContent("截止频率", value: String(format: "%.1f kHz", r.cutoffHz / 1000)) }
                }
                Section {
                    Chart {
                        ForEach(Array(r.spectrumDb.enumerated()), id: \.offset) { i, db in
                            AreaMark(x: .value("频率", Double(i) / Double(r.spectrumDb.count) * Double(r.nyquistHz) / 1000),
                                     yStart: .value("dB", -140), yEnd: .value("dB", max(-140, Double(db))))
                                .foregroundStyle(LinearGradient(colors: [.purple.opacity(0.3), .blue.opacity(0.8)], startPoint: .bottom, endPoint: .top))
                        }
                        if r.cutoffHz > 0 {
                            RuleMark(x: .value("截止", Double(r.cutoffHz) / 1000)).foregroundStyle(.orange)
                        }
                    }
                    .chartXAxisLabel("kHz")
                    .chartYAxisLabel("dB")
                    .frame(height: 220)
                } header: { Text("平均频谱") } footer: {
                    Text("取歌曲 20%、50%、80% 处各 8 秒计算。有损音频转成无损格式后，高频通常在 16~20 kHz 处被整齐截断。检测是启发式的，结论仅供参考。")
                }
            case .failed(let m):
                Text(m).foregroundStyle(.secondary)
            default:
                HStack { ProgressView(); Text("正在分析…").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("音质检测")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let url: URL? = song.isLocal ? song.localPath.map { AppDirs.documents.appendingPathComponent($0) } : app.downloads.fileFor(song.key)
            guard let url else { result = .failed("只能检测本地文件或已下载的歌"); return }
            if let r = await QualityAnalyzer.analyze(url) { result = .done(r) } else { result = .failed("无法分析这个文件（格式不支持或太短）") }
        }
    }
}
