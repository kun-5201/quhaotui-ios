import SwiftUI
import SafariServices
import UIKit

// MARK: - 金额与数字格式（审计第 1 节：余额/消耗类金额保留 3 位小数；
// 提现预计到账按 1% 手续费算保留 2 位小数；首页数字 ≥1000 按 K 格式化）

/// 3 位小数，nil 显示 0.000。
func fmt3(_ value: Double?) -> String {
    String(format: "%.3f", value ?? 0)
}

/// 2 位小数，nil 显示 0.00。
func fmt2(_ value: Double?) -> String {
    String(format: "%.2f", value ?? 0)
}

/// 数字格式化：站方首页数字 ≥1000 时格式化为 K
///（SPEC_DETAILS.md：`e>=1000` 则 `(e/1000).toFixed(1)`，末尾 `.0` 去掉加 `K`，
/// 如 1500→`1.5K`，2000→`2K`，否则原样显示；不是万级格式化）。
/// 保留 fmtWan 这个名字作兼容（调用方都用它），行为按站方 K 格式。
func fmtWan(_ value: Double?) -> String {
    fmtK(value)
}

/// K 格式化：≥1000 显示 x.xK（.0 去掉），否则按原值显示。
func fmtK(_ value: Double?) -> String {
    guard let value else { return "0" }
    if abs(value) >= 1000 {
        var text = String(format: "%.1f", value / 1000)
        if text.hasSuffix(".0") { text = String(text.dropLast(2)) }
        return text + "K"
    }
    if value == value.rounded() {
        return String(format: "%.0f", value)
    }
    return String(format: "%.2f", value)
}

/// 整数格式化，nil 显示 0。
func fmtInt(_ value: Int?) -> String {
    String(value ?? 0)
}

func todayString() -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: Date())
}

func yesterdayString() -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: Date().addingTimeInterval(-86400))
}

// MARK: - 颜色

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r, g, b, a: Double
        switch cleaned.count {
        case 6:
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
            a = 1
        case 8:
            a = Double((value >> 24) & 0xFF) / 255
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
        default:
            r = 0; g = 0; b = 0; a = 1
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}

/// 站方状态字典下发的颜色是 hex 字符串，解析失败用灰色兜底。
func colorFromHex(_ hex: String?, fallback: Color = .gray) -> Color {
    guard let hex, !hex.isEmpty else { return fallback }
    return Color(hex: hex)
}

// MARK: - Toast（AppState.toastMessage 驱动，ContentView 里挂载）

struct ToastOverlay: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack {
            Spacer()
            if let message = appState.toastMessage {
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.85))
                    .cornerRadius(8)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 40)
                    .transition(.opacity)
                    .task(id: message) {
                        try? await Task.sleep(nanoseconds: 2_500_000_000)
                        if appState.toastMessage == message {
                            appState.toastMessage = nil
                        }
                    }
            }
        }
        .animation(.easeInOut, value: appState.toastMessage)
    }
}

// MARK: - 空态 / 加载失败 / 加载中
//
// 真机核对第 10 条：超时、加载失败一律给友好提示 + 重试按钮，不要一直转圈；
// 服务端下发为空时显示空态，不留白屏。

struct EmptyStateView: View {
    var message: String = "暂无相关记录"

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray")
                .font(.largeTitle)
                .foregroundColor(.gray)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

struct ErrorStateView: View {
    var message: String
    var retryTitle: String = "重新加载"
    var onRetry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title)
                .foregroundColor(.orange)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button(retryTitle, action: onRetry)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

struct LoadingStateView: View {
    var message: String = "加载中…"

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

// MARK: - 短信验证码 60 秒倒计时

@MainActor
final class SmsCountdown: ObservableObject {
    @Published var secondsLeft: Int = 0
    private var timer: Timer?

    var isCounting: Bool { secondsLeft > 0 }

    var buttonTitle: String {
        isCounting ? "\(secondsLeft)秒后重发" : "获取验证码"
    }

    func start(seconds: Int = 60) {
        secondsLeft = seconds
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.secondsLeft -= 1
                if self.secondsLeft <= 0 {
                    self.timer?.invalidate()
                    self.timer = nil
                }
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        secondsLeft = 0
    }
}

// MARK: - 图文验证码
//
// GET /login/getCaptcha 返回 {image, key}；image 可能是 base64（带或不带
// data:image/...;base64, 前缀）或 URL，三种都兼容。
// 真机核对第 10 条：图片两次加载失败——加载失败时显示“点击重试”，点图重新拉取。

struct CaptchaImageView: View {
    var imageString: String
    var onRetry: () -> Void

    @State private var uiImage: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
            } else if failed {
                Button("点击重试", action: onRetry)
                    .font(.footnote)
                    .foregroundColor(.blue)
            } else {
                ProgressView()
            }
        }
        .onAppear(perform: decode)
        .onChange(of: imageString) { _ in decode() }
        .onTapGesture {
            if failed { onRetry() }
        }
    }

    private func decode() {
        failed = false
        uiImage = nil
        let raw = imageString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { failed = true; return }
        if raw.hasPrefix("http"), let url = URL(string: raw) {
            // 图是 URL 时：不走缓存（同一地址可能对应不同 key 的图，
            // 缓存会把旧图贴到新 key 上，输对了也报图形码错误），
            // 且回包时只认当前这张图，慢回来的旧图不覆盖新图。
            let wanted = imageString
            Task {
                var request = URLRequest(url: url)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                if let (data, _) = try? await URLSession.shared.data(for: request),
                   let image = UIImage(data: data) {
                    await MainActor.run {
                        if imageString == wanted { uiImage = image }
                    }
                } else {
                    await MainActor.run {
                        if imageString == wanted { failed = true }
                    }
                }
            }
            return
        }
        let base64 = raw.contains(",") ? String(raw.split(separator: ",", maxSplits: 1).last ?? "") : raw
        if let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
           let image = UIImage(data: data) {
            uiImage = image
        } else {
            failed = true
        }
    }
}

// MARK: - HTML 正文（常见问题详情、协议弹窗）

/// HTML 正文：文字段照常解析，`<img>` 单独用 AsyncImage 加载。
/// 之前整段走 NSAttributedString 解析 HTML：它不加载远程图片，`<img>` 只剩
/// 一个空附件，Text 显示成 [OBJ] 占位符——常见问题详情的教程图全是这样丢的
/// （用户 2026-12-02 截图：每步后面的图都只剩 [OBJ]）。
/// 改法：按 <img> 把 HTML 切成文字段和图片段，文字段仍用原来的解析，
/// 图片段直接加载原地址（相对地址按站方根地址补全），失败显示“图片加载失败”，
/// 不用网页容器套壳。协议弹窗是纯文字 HTML，无图，走同一路、显示不变。
struct HTMLText: View {
    var html: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .text(let part):
                    Text(attributed(from: part))
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .image(let url):
                    RemoteHTMLImage(url: url)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private enum HTMLSegment {
        case text(String)
        case image(URL)
    }

    /// 按 <img src> 切段：文字段与图片段按原文顺序交错。
    private var segments: [HTMLSegment] {
        let pattern = "<img[^>]+src\\s*=\\s*[\"']([^\"']+)[\"']"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return [.text(html)]
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [.text(html)] }
        var result: [HTMLSegment] = []
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                let text = ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result.append(.text(text))
                }
            }
            let src = ns.substring(with: m.range(at: 1))
            if let url = absoluteImageURL(src) {
                result.append(.image(url))
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            let text = ns.substring(from: cursor)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(.text(text))
            }
        }
        return result.isEmpty ? [.text(html)] : result
    }

    /// 图片地址：绝对地址直接用，相对地址按站方根地址补全。
    private func absoluteImageURL(_ src: String) -> URL? {
        let trimmed = src.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), url.scheme != nil { return url }
        return URL(string: trimmed, relativeTo: URL(string: "https://helpuser.quhaotui.com/"))
    }

    private func attributed(from html: String) -> AttributedString {
        // AttributedString 的 data/html 初始化器在本 SDK 上解析不到
        // （编不过：expected 'localized:options:'），改走老牌的
        // NSAttributedString HTML 解析再转 AttributedString。
        if let data = html.data(using: .utf8),
           let ns = try? NSAttributedString(
               data: data,
               options: [.documentType: NSAttributedString.DocumentType.html,
                         .characterEncoding: String.Encoding.utf8.rawValue],
               documentAttributes: nil
           ) {
            return AttributedString(ns)
        }
        // 解析失败：去标签后当纯文本显示，绝不空白。
        let plain = html
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
        return AttributedString(plain)
    }
}

/// HTML 正文里的远程图：满宽按比例显示，加载中灰底占位，失败给文案。
private struct RemoteHTMLImage: View {
    var url: URL

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .empty:
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(8)
            case .success(let image):
                image
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .cornerRadius(8)
            case .failure:
                Text("图片加载失败")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 60)
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(8)
            @unknown default:
                EmptyView()
            }
        }
    }
}

// MARK: - SFSafariViewController（站外 H5 支付用，不跳出 App；
// 不用网页容器套壳、不套网站壳子）

struct SafariView: UIViewControllerRepresentable {
    var url: URL
    var onDismiss: (() -> Void)?

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onDismiss: onDismiss)
    }

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        var onDismiss: (() -> Void)?

        init(onDismiss: (() -> Void)?) {
            self.onDismiss = onDismiss
        }

        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            onDismiss?()
        }
    }
}

// MARK: - 系统分享（客服二维码长按保存/分享、邀请链接复制兜底、报表下载后分享）
//
// 二维码“长按保存”走系统分享页：分享页里的“存储图像/存储到文件”由系统进程
// 执行，App 本身不需要相册权限，所以不声明 NSPhotoLibraryAddUsageDescription。

struct ActivityView: UIViewControllerRepresentable {
    var items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 通用小组件

/// 带标题的字段行。
struct FieldRow<Content: View>: View {
    var title: String
    var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .top) {
            Text(title)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .frame(width: 88, alignment: .leading)
            content
        }
    }
}

/// 灰色说明文字块。
struct HintText: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
