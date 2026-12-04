import SwiftUI
import WebKit

// MARK: - 登录 / 注册 / 密码相关页面
//
// 依据：GAP_AUDIT.md 3.1 / 3.2 / 3.10 / 3.11 / 3.12 / 3.17 与第 7 节真机核对，
// 字段与校验逐条对过站方 JS 分块（登录 107、注册 340、忘记密码 570、
// 修改密码 141、绑定密码 335、代理登录 682、协议 232）。
// 全部调用真实接口，不编假数据；失败一律 toast 服务端返回的错误文案，
// 不静默吞掉。code -2000 由 QuAPI 发 .quSessionExpired 通知、AppState 统一
// 清登录态，这里不写任何退出逻辑。

// MARK: - 本文件内共用的小工具

/// 限长输入绑定：手机号只留数字并截到 11 位，密码截到 20 位，图文验证码截到 6 位，短信验证码截到 8 位。
private func limitedBinding(_ value: Binding<String>, maxLength: Int, digitsOnly: Bool = false, uppercased: Bool = false) -> Binding<String> {
    Binding(
        get: { value.wrappedValue },
        set: { newValue in
            var text = newValue
            if digitsOnly {
                text = text.filter { $0.isNumber }
            }
            if uppercased {
                text = text.uppercased()
            }
            value.wrappedValue = String(text.prefix(maxLength))
        }
    )
}

/// 站方邀请参数：未登录时从 `?inviteId=&owner_id=` 存下，登录/注册时带上。
/// 站方以 localStorage 存，App 内以 UserDefaults 的 qu.inviteId / qu.ownerId 存；
/// 空值与字面 "undefined" 不提交（与站方 JS 的判断一致）。
private func storedInviteParams() -> [String: String] {
    var params: [String: String] = [:]
    let inviteId = UserDefaults.standard.string(forKey: "qu.inviteId") ?? ""
    let ownerId = UserDefaults.standard.string(forKey: "qu.ownerId") ?? ""
    if !inviteId.isEmpty, inviteId != "undefined" {
        params["inviter"] = inviteId
    }
    if !ownerId.isEmpty, ownerId != "undefined" {
        params["owner_id"] = ownerId
    }
    return params
}

/// 登录/注册成功后邀请参数即已消费，清除，避免下次登录重复带上（站方登录成功后同样删除）。
private func clearStoredInviteParams() {
    UserDefaults.standard.removeObject(forKey: "qu.inviteId")
    UserDefaults.standard.removeObject(forKey: "qu.ownerId")
}

/// 登录成功后的统一跳转（站方 /Login/login 与 /Agent/login 共用同一套逻辑）：
/// new_user==1 → 绑定密码；is_agent==1 → 统计页（agentLanding）；
/// is_inviter → 弹「邀请失败，只能邀请新用户」；其余情况不做跳转，
/// ContentView 见 isLoggedIn 为真会自动切到首页。
@MainActor
private func handleLoginSuccess(appState: AppState, data: Any) {
    let result = appState.auth.applyLoginData(data)
    clearStoredInviteParams()
    if result.newUser {
        appState.navigate(to: .bindPassword)
    } else if result.isAgent {
        appState.agentLanding = true
    } else if result.isInviter {
        appState.toast("邀请失败，只能邀请新用户")
    }
}

// MARK: - 图文验证码状态

/// GET /login/getCaptcha：拉取 {image, key}。
/// 拉取失败时清空图片与 key，CaptchaImageView 显示「点击重试」，
/// 并 toast 站方文案「图文验证码获取失败，请重试！」。
@MainActor
private final class CaptchaState: ObservableObject {
    @Published var image = ""
    @Published var key = ""

    func refresh(appState: AppState) async {
        do {
            let data = try await QuAPI.getCaptcha()
            if let dict = anyDict(data) {
                let captcha = CaptchaData(dict)
                image = captcha.image
                key = captcha.key
            } else {
                throw APIError.invalidResponse
            }
        } catch {
            image = ""
            key = ""
            appState.toast("图文验证码获取失败，请重试！")
        }
    }
}

/// 图文验证码输入行：输入框 + 点图刷新的验证码图。
@MainActor
private struct CaptchaRow: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var captcha: CaptchaState
    @Binding var code: String
    @State private var showZoom = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 图文验证码字符是大写字母+数字（站方图里如 X52Q）；
            // iOS 键盘默认小写，输小写服务端不认，所以输入即转大写，
            // 键盘也直接弹大写字母盘，用户照图上看到的输就行。
            TextField("请输入图文验证码", text: limitedBinding($code, maxLength: 6, uppercased: true))
                .textFieldStyle(.roundedBorder)
                .autocapitalization(.none)
                .textInputAutocapitalization(.characters)
                .keyboardType(.asciiCapable)
                .disableAutocorrection(true)
            // 图默认就放大显示：原图只有 120×40，字符重叠、干扰线多，
            // 小图根本认不清，这是用户反复报错的主因；放大后直接看清，
            // 不用再去找放大镜。点图或点「换一张」都换一张新的，
            // 图一换就清空输入框——旧码对不上新图，留着只会让用户
            // 反复拿旧码去试新图。
            CaptchaImageView(imageString: captcha.image) {
                Task { code = ""; await captcha.refresh(appState: appState) }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 96)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(8)
            .onTapGesture {
                Task { code = ""; await captcha.refresh(appState: appState) }
            }
            HStack(spacing: 16) {
                Button("换一张") {
                    Task { code = ""; await captcha.refresh(appState: appState) }
                }
                .font(.footnote)
                Button("放大看") {
                    showZoom = true
                }
                .font(.footnote)
                Spacer()
                Text("点图也可换一张")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .sheet(isPresented: $showZoom) {
            CaptchaZoomSheet(captcha: captcha, code: $code)
        }
    }
}

/// 验证码放大页：图放大看清，换一张后自动清空输入框。
@MainActor
private struct CaptchaZoomSheet: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var captcha: CaptchaState
    @Binding var code: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                CaptchaImageView(imageString: captcha.image) {
                    Task { code = ""; await captcha.refresh(appState: appState) }
                }
                .frame(width: 300, height: 100)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(12)
                Text("照图上的字符输入，大写字母加数字")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Button("换一张") {
                    Task { code = ""; await captcha.refresh(appState: appState) }
                }
                .buttonStyle(.borderedProminent)
                Spacer()
            }
            .padding()
            .navigationTitle("验证码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

/// 「我已阅读并同意《用户服务协议》」勾选行：未勾选就提交时，
/// 各页按站方文案弹「请阅读并勾选用户协议！」。
@MainActor
private struct AgreementCheckRow: View {
    @Binding var agreed: Bool
    @Binding var showAgreement: Bool

    var body: some View {
        HStack(spacing: 4) {
            Button {
                agreed.toggle()
            } label: {
                Image(systemName: agreed ? "checkmark.square.fill" : "square")
                    .foregroundColor(agreed ? .blue : .secondary)
            }
            .buttonStyle(.plain)
            Text("我已阅读并同意")
                .font(.footnote)
                .foregroundColor(.secondary)
            Button("《用户服务协议》") {
                showAgreement = true
            }
            .font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 提交按钮：忙时转圈并禁用，避免重复提交。
@MainActor
private struct SubmitButton: View {
    var title: String
    var isBusy: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                if isBusy {
                    ProgressView()
                        .tint(.white)
                }
                Text(title)
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent)
        .disabled(isBusy)
    }
}

// MARK: - 协议弹窗

/// 协议弹窗：标题 + 可滚动的协议全文 + 底部关闭按钮。
@MainActor
struct AgreementSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(AgreementText.full)
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("趣好推投流平台用户服务协议")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - 登录页

/// 登录页（路由 /login，未登录时的根页），v1.0.4 改走站方原页。
///
/// 原生登录的图文验证码在 App 里 100% 被服务端拒（v1.0.0–v1.0.3 三版都修不通）：
/// 同样的码+key、同样的请求构造、同样的 UA、同样的 token 头，curl 直连全部通过；
/// 服务端、手机号、请求格式、缓存、token 头逐一实测排除；只剩手机端运行时网络
/// 这一层无法从本机复现（key 疑似绑定请求 IP，手机 5G 下取码与提交走不同出口）。
/// 根因未定位前不再盲猜：登录这一步改用 WKWebView 打开站方自己的登录页，
/// 站方自己的 JS 在里面取码、发短信、提交——这条路用户在手机浏览器上已验证
/// 能登上（2026-12-02 03:42）。App 只从 localStorage 读 token，登上后其余
/// 全部功能仍是原生界面，不是套壳。做法同哲风壁纸 v2.1.8（用户在那边亲口定
/// 的“调取他是怎么认苹果的浏览器登录”）。
@MainActor
struct LoginView: View {
    @EnvironmentObject var appState: AppState
    @StateObject private var webViewBox = WebViewBox()
    @State private var didSucceed = false
    @State private var webKey = UUID()

    private static let loginURL = URL(string: "https://helpuser.quhaotui.com/#/login")!

    var body: some View {
        VStack(spacing: 0) {
            Text("登录使用站方原页，验证码在页内完成；登录成功后自动回到 App，其余功能均为原生界面。")
                .font(.footnote)
                .foregroundColor(.secondary)
                .padding(.horizontal)
                .padding(.vertical, 8)
            QuhaotuiSiteWebView(url: Self.loginURL, box: webViewBox)
                .id(webKey)
            HStack {
                Button("回到登录页") { webKey = UUID() }
                Spacer()
                Button("刷新") { webKey = UUID() }
            }
            .font(.footnote)
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
        .navigationTitle("登录")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled, !didSucceed {
                if await checkLoginFromWebView() { break }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    /// 每 2 秒从 WebView 的 localStorage 里取 token；读到先问一次服务端，
    /// 校验通过才算登录成功。
    /// 分支按站方自己的跳转判断：#/bindPassword → 绑定密码；#/statistics →
    /// 代理统计页；其余（#/home）直接进首页。ContentView 见 isLoggedIn 为真
    /// 自动切到首页，这里不用 dismiss。
    ///
    /// 一定要先校验（v1.0.9 修“一直闪屏无法登录”）：站方 token 会过期，
    /// 过期后 WebView 的 localStorage 里还留着旧 token。旧版读到就直接存、
    /// 直接进首页，首页一调接口就 -2000 退出登录、回登录页、又读到旧 token、
    /// 又进首页……登录页和首页来回切，就是闪屏。校验不过（-2000）就把旧
    /// token 从 WebView 里清掉，留在登录页让用户重登；网络错误不清除，
    /// 只当这次没读到，等下一轮。
    private func checkLoginFromWebView() async -> Bool {
        guard !didSucceed, let webView = webViewBox.webView else { return false }
        let token: String? = await withCheckedContinuation { continuation in
            webView.evaluateJavaScript("localStorage.getItem('token')") { result, _ in
                continuation.resume(returning: result as? String)
            }
        }
        guard let token, !token.isEmpty else { return false }
        QuAPI.token = token
        do {
            _ = try await QuAPI.getUserInfo()
        } catch {
            QuAPI.token = nil
            if let apiError = error as? APIError, case .sessionExpired = apiError {
                await clearWebViewToken(webView)
            }
            return false
        }
        didSucceed = true
        let url = webView.url?.absoluteString ?? ""
        let _ = appState.auth.applyLoginData(["token": token])
        clearStoredInviteParams()
        if url.contains("#/bindPassword") {
            appState.navigate(to: .bindPassword)
        } else if url.contains("#/statistics") {
            appState.agentLanding = true
        }
        return true
    }

    /// 把过期 token 从 WebView 的 localStorage 里清掉，避免下一轮又读到它。
    private func clearWebViewToken(_ webView: WKWebView) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            webView.evaluateJavaScript("localStorage.removeItem('token')") { _, _ in
                continuation.resume()
            }
        }
    }
}

/// 持有 WKWebView 的盒子：UIViewRepresentable 的 makeUIView 里把建好的
/// WebView 交出来，供 SwiftUI 侧的 localStorage 轮询用。
private final class WebViewBox: ObservableObject {
    var webView: WKWebView?
}

/// 站方登录页的 WKWebView（系统浏览器内核，默认手机 UA）：
/// 站方自己的登录流程（手机号/短信/图文验证码、注册、忘记密码、代理登录）
/// 全程在里面跑，App 不插手，只从 localStorage 读 token。
private struct QuhaotuiSiteWebView: UIViewRepresentable {
    let url: URL
    let box: WebViewBox

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        box.webView = webView
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - 注册页

/// 注册页（路由 /register）。
/// 手机号 + 登录密码（20 位）+ 确认登录密码 + 图文验证码 + 短信验证码
/// （smsType "register"，60 秒倒计时）+ 邀请码（选填，真机核对新增字段，
/// 站方 JS 的注册表单里没有这个输入框）+ 协议勾选。
/// 前端只校验各字段非空，不校验两次密码是否一致，以后端为准（站方同样做法）。
/// 成功弹「注册成功」对话框 → 点「立即登录」回登录页。
@MainActor
struct RegisterView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var captcha = CaptchaState()
    @StateObject private var smsCountdown = SmsCountdown()

    @State private var mobile = ""
    @State private var password = ""
    @State private var againPassword = ""
    @State private var captchaCode = ""
    @State private var smsCode = ""
    @State private var inviteCode = ""
    @State private var agreed = false
    @State private var showAgreement = false
    @State private var isBusy = false
    @State private var showSuccess = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                TextField("请输入手机号", text: limitedBinding($mobile, maxLength: 11, digitsOnly: true))
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numberPad)
                SecureField("请输入登录密码", text: limitedBinding($password, maxLength: 20))
                    .textFieldStyle(.roundedBorder)
                SecureField("请输入确认登录密码", text: limitedBinding($againPassword, maxLength: 20))
                    .textFieldStyle(.roundedBorder)
                CaptchaRow(captcha: captcha, code: $captchaCode)
                HStack(spacing: 12) {
                    TextField("请输入短信验证码", text: limitedBinding($smsCode, maxLength: 8, digitsOnly: true))
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numberPad)
                    Button(smsCountdown.buttonTitle) {
                        Task { await sendSmsCode() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(smsCountdown.isCounting || isBusy)
                }
                TextField("邀请码（选填）", text: $inviteCode)
                    .textFieldStyle(.roundedBorder)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                AgreementCheckRow(agreed: $agreed, showAgreement: $showAgreement)
                SubmitButton(title: "注册", isBusy: isBusy) {
                    Task { await submitRegister() }
                }
            }
            .padding()
        }
        .navigationTitle("注册")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            captchaCode = ""
            await captcha.refresh(appState: appState)
        }
        .sheet(isPresented: $showAgreement) {
            AgreementSheet()
        }
        .alert("提示", isPresented: $showSuccess) {
            Button("立即登录") {
                dismiss()
            }
        } message: {
            Text("注册成功")
        }
    }

    private func sendSmsCode() async {
        guard !mobile.isEmpty else {
            appState.toast("请输入手机号码！")
            return
        }
        guard !captchaCode.isEmpty else {
            appState.toast("请输入图文验证码！")
            return
        }
        smsCountdown.start()
        do {
            _ = try await QuAPI.sendSmsCode(mobile: mobile, captchaCode: captchaCode, captchaKey: captcha.key)
            appState.toast(QuAPI.lastServerMessage ?? "短信验证码已发送")
        } catch {
            smsCountdown.stop()
            appState.toast(error.localizedDescription)
            captchaCode = ""
            await captcha.refresh(appState: appState)
        }
    }

    private func submitRegister() async {
        guard !isBusy else { return }
        guard !mobile.isEmpty else {
            appState.toast("请输入手机号码！")
            return
        }
        guard !password.isEmpty else {
            appState.toast("请输入密码！")
            return
        }
        guard !againPassword.isEmpty else {
            appState.toast("请确认登录密码！")
            return
        }
        guard !captchaCode.isEmpty else {
            appState.toast("请输入图文验证码！")
            return
        }
        guard !smsCode.isEmpty else {
            appState.toast("请输入验证码！")
            return
        }
        guard agreed else {
            appState.toast("请阅读并勾选用户协议！")
            return
        }
        isBusy = true
        defer { isBusy = false }
        var form: [String: String] = [
            "mobile": mobile,
            "password": password,
            "againPassword": againPassword,
            "code": smsCode,
            "captcha_code": captchaCode,
            "captcha_key": captcha.key,
        ]
        // 邀请码（选填）：用户手填的优先于链接里存下的 inviteId；
        // 都没有时用存下的 inviteId / ownerId（站方做法）。
        var inviteParams = storedInviteParams()
        let typedInvite = inviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typedInvite.isEmpty {
            inviteParams["inviter"] = typedInvite
        }
        form.merge(inviteParams) { _, new in new }
        do {
            let data = try await QuAPI.register(form: form)
            clearStoredInviteParams()
            if let dict = anyDict(data), (anyInt(dict["is_inviter"]) == 1 || anyBool(dict["is_inviter"]) == true) {
                appState.toast("邀请失败，只能邀请新用户")
            }
            showSuccess = true
        } catch {
            // 注册失败即刷新图文验证码（站方 code 203 的处理，同登录页）。
            appState.toast(error.localizedDescription)
            captchaCode = ""
            await captcha.refresh(appState: appState)
        }
    }
}

// MARK: - 忘记密码页

/// 忘记密码页（路由 /forgetPassword）。
/// 手机号 + 新密码 + 确认新密码 + 图文验证码 + 短信验证码
/// （QuAPI.resetPwdSmsCode，smsType "register"，60 秒倒计时），
/// 提交 QuAPI.resetPwdByMobile；成功弹「密码重置成功」→ 点「立即登录」回登录页。
@MainActor
struct ForgetPasswordView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var captcha = CaptchaState()
    @StateObject private var smsCountdown = SmsCountdown()

    @State private var mobile = ""
    @State private var password = ""
    @State private var passwordAgain = ""
    @State private var captchaCode = ""
    @State private var smsCode = ""
    @State private var isBusy = false
    @State private var showSuccess = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                TextField("请输入手机号", text: limitedBinding($mobile, maxLength: 11, digitsOnly: true))
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numberPad)
                SecureField("请输入新密码", text: limitedBinding($password, maxLength: 20))
                    .textFieldStyle(.roundedBorder)
                SecureField("请确认新密码", text: limitedBinding($passwordAgain, maxLength: 20))
                    .textFieldStyle(.roundedBorder)
                CaptchaRow(captcha: captcha, code: $captchaCode)
                HStack(spacing: 12) {
                    TextField("请输入短信验证码", text: limitedBinding($smsCode, maxLength: 8, digitsOnly: true))
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numberPad)
                    Button(smsCountdown.buttonTitle) {
                        Task { await sendSmsCode() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(smsCountdown.isCounting || isBusy)
                }
                SubmitButton(title: "确认修改", isBusy: isBusy) {
                    Task { await submitReset() }
                }
                HStack {
                    Text("已有账号，")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Button("立即登录") {
                        dismiss()
                    }
                    .font(.footnote)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
        }
        .navigationTitle("忘记密码")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            captchaCode = ""
            await captcha.refresh(appState: appState)
        }
        .alert("提示", isPresented: $showSuccess) {
            Button("立即登录") {
                dismiss()
            }
        } message: {
            Text("密码重置成功")
        }
    }

    private func sendSmsCode() async {
        guard !mobile.isEmpty else {
            appState.toast("请输入手机号码！")
            return
        }
        guard !captchaCode.isEmpty else {
            appState.toast("请输入图文验证码！")
            return
        }
        smsCountdown.start()
        do {
            _ = try await QuAPI.resetPwdSmsCode(mobile: mobile, captchaCode: captchaCode, captchaKey: captcha.key)
            appState.toast(QuAPI.lastServerMessage ?? "短信验证码已发送")
        } catch {
            smsCountdown.stop()
            appState.toast(error.localizedDescription)
            captchaCode = ""
            await captcha.refresh(appState: appState)
        }
    }

    private func submitReset() async {
        guard !isBusy else { return }
        // 校验顺序与站方一致：手机号 → 短信验证码 → 新密码 → 确认新密码。
        guard !mobile.isEmpty else {
            appState.toast("请输入手机号码！")
            return
        }
        guard !smsCode.isEmpty else {
            appState.toast("请输入验证码！")
            return
        }
        guard !password.isEmpty else {
            appState.toast("请输入密码！")
            return
        }
        guard !passwordAgain.isEmpty else {
            appState.toast("请确认新密码！")
            return
        }
        guard !captchaCode.isEmpty else {
            appState.toast("请输入图文验证码！")
            return
        }
        isBusy = true
        defer { isBusy = false }
        let form: [String: String] = [
            "mobile": mobile,
            "password": password,
            "password_again": passwordAgain,
            "code": smsCode,
            "captcha_code": captchaCode,
            "captcha_key": captcha.key,
        ]
        do {
            _ = try await QuAPI.resetPwdByMobile(form: form)
            showSuccess = true
        } catch {
            // 失败即刷新图文验证码（站方 code 203 的处理，同登录页）。
            appState.toast(error.localizedDescription)
            captchaCode = ""
            await captcha.refresh(appState: appState)
        }
    }
}

// MARK: - 修改密码页

/// 修改密码页（路由 /editPassword，登录态内页）。
/// 当前密码 + 新密码 + 确认新密码（各 20 位），提交 QuAPI.restPassword。
/// 成功弹提示 → 点「立即登录」调 appState.logout()（内部调 QuAPI.logout
/// 并清登录态）回登录页。页内有「忘记密码？」入口。
/// 超时/失败不一直转圈：下方出 ErrorStateView 友好提示 + 重试按钮，
/// 点重试重新提交（真机核对：修改密码页曾出现一次请求超时）。
/// 注意：站方 /editPassword 成功弹窗的文案字面写的是「密码重置成功」
/// （分块 141，疑似站方复制粘贴），这里按语义写「密码修改成功！」。
@MainActor
struct EditPasswordView: View {
    @EnvironmentObject var appState: AppState

    @State private var oldPassword = ""
    @State private var password = ""
    @State private var passwordAgain = ""
    @State private var isBusy = false
    @State private var showSuccess = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                SecureField("请输入当前密码", text: limitedBinding($oldPassword, maxLength: 20))
                    .textFieldStyle(.roundedBorder)
                SecureField("请输入新密码", text: limitedBinding($password, maxLength: 20))
                    .textFieldStyle(.roundedBorder)
                SecureField("请确认新密码", text: limitedBinding($passwordAgain, maxLength: 20))
                    .textFieldStyle(.roundedBorder)
                SubmitButton(title: "确认修改", isBusy: isBusy) {
                    Task { await submitChange() }
                }
                HStack {
                    Spacer()
                    NavigationLink("忘记密码？") {
                        ForgetPasswordView()
                    }
                    .font(.footnote)
                }
                if let errorMessage {
                    ErrorStateView(message: errorMessage, retryTitle: "重试") {
                        Task { await submitChange() }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("修改密码")
        .navigationBarTitleDisplayMode(.inline)
        .alert("提示", isPresented: $showSuccess) {
            Button("立即登录") {
                Task { await appState.logout() }
            }
        } message: {
            Text("密码修改成功！")
        }
    }

    private func submitChange() async {
        guard !isBusy else { return }
        guard !oldPassword.isEmpty else {
            appState.toast("请输入当前密码！")
            return
        }
        guard !password.isEmpty else {
            appState.toast("请输入密码！")
            return
        }
        guard !passwordAgain.isEmpty else {
            appState.toast("请确认新密码！")
            return
        }
        errorMessage = nil
        isBusy = true
        defer { isBusy = false }
        do {
            _ = try await QuAPI.restPassword(oldPassword: oldPassword, password: password, passwordAgain: passwordAgain)
            showSuccess = true
        } catch {
            // 不吞错误：toast 服务端文案，同时留 ErrorStateView + 重试按钮。
            appState.toast(error.localizedDescription)
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 绑定密码页

/// 绑定密码页（路由 /bindPassword）：免密登录的新用户首次设密码。
/// 密码 + 确认密码 → QuAPI.bindPassword → toast 提示 → 回首页；
/// 右上角「跳过」直接回首页（popToRoot）。
/// 注意：站方成功时 toast 的是接口信封里的 msg，但核心层 QuAPI 成功时
/// 只返回 data、不回传 msg，所以这里 toast 不到服务端原话，只能 toast
/// 「密码设置成功」；要原样 toast 服务端 msg 需 APIClient 改动，不在本文件内。
@MainActor
struct BindPasswordView: View {
    @EnvironmentObject var appState: AppState

    @State private var password = ""
    @State private var passwordAgain = ""
    @State private var isBusy = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                SecureField("请输入密码", text: limitedBinding($password, maxLength: 20))
                    .textFieldStyle(.roundedBorder)
                SecureField("请确认密码", text: limitedBinding($passwordAgain, maxLength: 20))
                    .textFieldStyle(.roundedBorder)
                SubmitButton(title: "设置密码", isBusy: isBusy) {
                    Task { await submitBind() }
                }
            }
            .padding()
        }
        .navigationTitle("绑定密码")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("跳过") {
                    appState.popToRoot()
                }
            }
        }
    }

    private func submitBind() async {
        guard !isBusy else { return }
        guard !password.isEmpty else {
            appState.toast("请输入密码！")
            return
        }
        guard !passwordAgain.isEmpty else {
            appState.toast("请确认密码！")
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            _ = try await QuAPI.bindPassword(password: password, passwordAgain: passwordAgain)
            appState.toast(QuAPI.lastServerMessage ?? "密码设置成功")
            appState.popToRoot()
        } catch {
            appState.toast(error.localizedDescription)
        }
    }
}

// MARK: - 代理登录页

/// 代理登录页（路由 /AgentLogin，PC 端 Element Plus 表单的移动端重排）。
/// 账号 + 密码 + 记住密码（Keychain 存取：AuthStore.saveAgentAccount/load，
/// 初次进页自动回填；站方用 localStorage 存明文账号 + AES 密码，
/// App 内改走 Keychain，不复刻站方存法）。
/// 调 QuAPI.agentLogin；成功逻辑与普通登录相同（new_user → 绑定密码，
/// is_agent → 统计页即 agentLanding = true）。
/// 注意：本页目前没有入口接线（ContentView 里没有它的路由/入口），
/// 需编排方决定从哪里进（登录页入口或统计页入口），本文件只负责页面本身。
@MainActor
struct AgentLoginView: View {
    @EnvironmentObject var appState: AppState

    @State private var mobile = ""
    @State private var password = ""
    @State private var remember = false
    @State private var isBusy = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                TextField("请输入账号", text: $mobile)
                    .textFieldStyle(.roundedBorder)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                SecureField("请输入密码", text: limitedBinding($password, maxLength: 20))
                    .textFieldStyle(.roundedBorder)
                Toggle("记住密码", isOn: $remember)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SubmitButton(title: "登录", isBusy: isBusy) {
                    Task { await submitAgentLogin() }
                }
            }
            .padding()
        }
        .navigationTitle("代理登录")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // 初次进页自动回填记住的账号密码。
            if appState.auth.agentRemembered {
                remember = true
                if let savedMobile = appState.auth.agentSavedMobile {
                    mobile = savedMobile
                }
                if let savedPassword = appState.auth.agentSavedPassword {
                    password = savedPassword
                }
            }
        }
    }

    private func submitAgentLogin() async {
        guard !isBusy else { return }
        guard !mobile.isEmpty else {
            appState.toast("请输入账号！")
            return
        }
        guard !password.isEmpty else {
            appState.toast("请输入密码！")
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let data = try await QuAPI.agentLogin(mobile: mobile, password: password)
            appState.auth.saveAgentAccount(mobile: mobile, password: password, remember: remember)
            handleLoginSuccess(appState: appState, data: data)
        } catch {
            appState.toast(error.localizedDescription)
        }
    }
}
