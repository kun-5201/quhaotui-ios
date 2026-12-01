import Foundation
import Security

/// Keychain 最小封装：只存 token 与代理登录记住的账号密码，
/// 不用 UserDefaults 明文存任何密码类东西。
enum KeychainStore {
    private static let service = "com.kun5201.quhaotui"

    @discardableResult
    static func save(_ value: String, account: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        delete(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func load(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8), !value.isEmpty
        else { return nil }
        return value
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// 登录状态。
///
/// 登录流程（GAP_AUDIT.md 3.1/3.17）：
/// - 手机号+密码登录，或短信验证码登录（/Login/login，互斥字段）
/// - 成功返回 {token, new_user, is_agent, is_inviter}：
///   new_user==1 → 去绑定密码；is_agent==1 → 去统计页
/// - token 存 Keychain；退出登录时清掉
/// - 代理登录的“记住密码”同样走 Keychain
@MainActor
final class AuthStore: ObservableObject {
    @Published private(set) var token: String?
    /// 免密登录（HelpUserpasswordFree）成功但 data 里没给 token 时，
    /// 服务端靠 Cookie 落登录态（URLSession 自动带 Cookie），
    /// 此时 token 为空但 cookieAuth 为真，接口照常能调。
    @Published private(set) var cookieAuth = false
    @Published private(set) var isAgent = false

    private enum Keys {
        static let token = "qu.token"
        static let agentMobile = "qu.agentMobile"
        static let agentPassword = "qu.agentPassword"
        static let agentRemember = "qu.agentRemember"
    }

    var isLoggedIn: Bool { (token != nil && !(token?.isEmpty ?? true)) || cookieAuth }

    init() {
        token = KeychainStore.load(account: Keys.token)
        QuAPI.token = token
    }

    /// 从 /Login/login 或 /Agent/login 的 data 字典保存登录态。
    /// 返回 (newUser, isAgent, isInviter)，调用方据此跳转。
    @discardableResult
    func applyLoginData(_ data: Any) -> (newUser: Bool, isAgent: Bool, isInviter: Bool) {
        let dict = anyDict(data) ?? [:]
        if let t = anyString(dict["token"]), !t.isEmpty {
            token = t
            QuAPI.token = t
            KeychainStore.save(t, account: Keys.token)
        }
        cookieAuth = false
        let newUser = anyInt(dict["new_user"]) == 1 || anyBool(dict["new_user"]) == true
        let agent = anyInt(dict["is_agent"]) == 1 || anyBool(dict["is_agent"]) == true
        let inviter = anyInt(dict["is_inviter"]) == 1 || anyBool(dict["is_inviter"]) == true
        isAgent = agent
        return (newUser, agent, inviter)
    }

    /// 免密登录成功、data 里没有 token 时调用：标记 Cookie 登录态。
    func markCookieAuth() {
        cookieAuth = true
    }

    func logout() {
        token = nil
        cookieAuth = false
        isAgent = false
        QuAPI.token = nil
        KeychainStore.delete(account: Keys.token)
    }

    // MARK: - 代理登录记住密码（Keychain）

    var agentRemembered: Bool {
        UserDefaults.standard.bool(forKey: Keys.agentRemember)
    }

    var agentSavedMobile: String? {
        KeychainStore.load(account: Keys.agentMobile)
    }

    var agentSavedPassword: String? {
        KeychainStore.load(account: Keys.agentPassword)
    }

    func saveAgentAccount(mobile: String, password: String, remember: Bool) {
        UserDefaults.standard.set(remember, forKey: Keys.agentRemember)
        if remember {
            KeychainStore.save(mobile, account: Keys.agentMobile)
            KeychainStore.save(password, account: Keys.agentPassword)
        } else {
            KeychainStore.delete(account: Keys.agentMobile)
            KeychainStore.delete(account: Keys.agentPassword)
        }
    }
}
