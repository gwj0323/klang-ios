import SwiftUI
import CoreImage.CIFilterBuiltins
import Photos

/// 扫码登录：二维码有效期倒计时、自动换码（最多 3 次）、手动刷新；网易云还可以粘贴 Cookie。
struct LoginView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var source: SongSource

    @State private var qr: QrCode?
    @State private var image: UIImage?
    @State private var state: QrState = .waiting
    @State private var message = ""
    @State private var busy = true
    @State private var unstable = false
    @State private var expiresAt = Date.distantFuture
    @State private var autoRefreshes = 0
    @State private var cookieSheet = false
    @State private var generation = 0

    private let lifetime: TimeInterval = 180
    private let maxAuto = 3

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white)
                if let image {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(12)
                } else if !busy {
                    Text("二维码获取失败").foregroundStyle(.black)
                }
                overlay
            }
            .frame(width: 260, height: 260)
            .onTapGesture { if !busy && state != .success { refresh(manual: true) } }

            Text(statusText).font(.headline).multilineTextAlignment(.center)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                if let sub = subText(ctx.date) {
                    Text(sub).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }

            HStack(spacing: 12) {
                Button { refresh(manual: true) } label: { Label("换一张", systemImage: "arrow.clockwise") }
                    .buttonStyle(.bordered)
                    .disabled(busy || state == .success)
                if image != nil {
                    Button { saveToPhotos() } label: { Label("存到相册", systemImage: "square.and.arrow.down") }
                        .buttonStyle(.bordered)
                }
            }
            Text("在这台手机上登录：把二维码存到相册，再在网易云音乐 App 的扫一扫里从相册选择。")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)

            if source == .netease {
                Button("用 Cookie 登录") { cookieSheet = true }.font(.subheadline)
            }
            Spacer()
        }
        .padding(24)
        .navigationTitle("登录\(source.label)")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: generation) { await run() }
        .sheet(isPresented: $cookieSheet) {
            CookieLoginSheet { dismiss() }
        }
    }

    @ViewBuilder
    private var overlay: some View {
        if busy {
            Color.white.opacity(0.75)
            ProgressView().tint(.gray)
        } else if state == .scanned || state == .expired || state == .error {
            Color.white.opacity(0.92)
            VStack(spacing: 8) {
                Image(systemName: state == .scanned ? "checkmark.circle" : "arrow.clockwise").font(.system(size: 40))
                Text(state == .scanned ? "已扫码\n请在手机上确认" : state == .expired ? "二维码已过期\n点击刷新" : "点击重试")
                    .font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
            }
            .foregroundStyle(Color(white: 0.25))
        }
    }

    private var statusText: String {
        if busy { return "正在获取二维码…" }
        switch state {
        case .scanned: return "已扫码，请在手机上确认"
        case .expired: return "二维码已过期"
        case .error: return message.isEmpty ? "登录失败" : message
        case .success: return "登录成功"
        case .waiting: return "打开\(source.label) App 扫码登录"
        }
    }

    private func subText(_ now: Date) -> String? {
        if busy { return nil }
        if unstable { return "网络不稳定，正在重试…" }
        if state == .expired { return "已连续换过 \(autoRefreshes) 次，为省流量暂停自动刷新" }
        if state == .waiting && expiresAt != .distantFuture {
            let left = max(0, Int(expiresAt.timeIntervalSince(now)))
            if left == 0 { return "二维码即将刷新…" }
            return String(format: "二维码 %d:%02d 后自动刷新", left / 60, left % 60) + (autoRefreshes > 0 ? " · 已自动换新" : "")
        }
        return nil
    }

    private func refresh(manual: Bool) {
        if manual { autoRefreshes = 0 }
        generation += 1
    }

    /// 取码并轮询：每 2 秒查一次；过期自动换码，连续 3 次后停下等手动刷新。
    private func run() async {
        busy = true
        state = .waiting
        unstable = false
        image = nil
        guard source == .netease, let code = try? await app.netease.createQr(), let content = code.content else {
            busy = false
            state = .error
            message = "二维码获取失败"
            return
        }
        qr = code
        image = Self.render(content)
        busy = false
        expiresAt = Date().addingTimeInterval(lifetime)
        var failures = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            let r = await app.netease.pollQr(code.key)
            if r.transient {
                failures += 1
                unstable = true
                if failures >= 5 { state = .error; message = "网络连接失败"; return }
                continue
            }
            failures = 0
            unstable = false
            state = r.state
            switch r.state {
            case .success:
                await app.syncNeteaseAccount()
                app.showToast("登录成功")
                dismiss()
                return
            case .expired:
                if autoRefreshes < maxAuto {
                    autoRefreshes += 1
                    generation += 1
                }
                return
            case .error:
                message = r.message
                return
            default:
                if Date() > expiresAt && state == .waiting && autoRefreshes < maxAuto {
                    autoRefreshes += 1
                    generation += 1
                    return
                }
            }
        }
    }

    static func render(_ text: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func saveToPhotos() {
        guard let image else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
            Task { @MainActor in app.showToast("已存到相册") }
        }
    }
}

struct CookieLoginSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var onDone: () -> Void
    @State private var text = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("粘贴 MUSIC_U 或整段 Cookie", text: $text, axis: .vertical)
                        .lineLimit(3...8)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) } else { Text("Cookie 等同于账号的登录权限，请勿提供给他人。") }
                }
            }
            .navigationTitle("Cookie 登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("登录") {
                        busy = true
                        Task {
                            do {
                                try await app.netease.loginWithCookie(text)
                                await app.syncNeteaseAccount()
                                dismiss()
                                onDone()
                            } catch {
                                self.error = error.localizedDescription
                            }
                            busy = false
                        }
                    }
                    .disabled(busy || text.isBlank)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
