import Foundation
import SwiftUI
import Combine

/// 提现档位：余额提现 type "1" / 返利提现 type "2"。
enum WithdrawMode: Hashable {
    case balance
    case rebate
}

/// App 内全部页面路由（NavigationStack 用）。
enum AppRoute: Hashable {
    case recharge
    case record
    case withdraw(WithdrawMode)
    case invite
    case problem
    case problemDetail(ProblemItem)
    case withdrawAccounts
    case placementCreate
    case placementEdit(TaskItem)
    case placementRepeat(TaskItem)
    case taskDetail(TaskItem)
    case paySuccess(payId: String)
    case statistics
    case editPassword
    case bindPassword
}

/// 全局状态：登录态、用户信息、服务端下发的字典、toast、导航。
@MainActor
final class AppState: ObservableObject {
    @Published var auth = AuthStore()
    @Published var userInfo: UserInfo?
    @Published var putTypes: [PutType] = []
    @Published var listStatus: [TaskStatusItem] = []
    @Published var regions: [RegionItem] = []
    @Published var toastMessage: String?
    @Published var navPath = NavigationPath()
    /// 登录后落地页：普通用户首页 / 代理用户统计页。
    @Published var agentLanding = false

    private var cancellables = Set<AnyCancellable>()
    private var sessionObserver: NSObjectProtocol?

    init() {
        // 登录态变化必须让 ContentView 立刻重绘：auth 是嵌套的 ObservableObject，
        // 只把它标 @Published 不够——内部 token 变了 AppState 自己不会发通知，
        // ContentView 读到的 isLoggedIn 还是旧值，登录成功也不跳转，
        // 杀掉重进才因为 init 时从 Keychain 读到 token 而进首页（v1.0.4 真机 bug）。
        auth.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        sessionObserver = NotificationCenter.default.addObserver(
            forName: .quSessionExpired, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleSessionExpired()
            }
        }
    }

    deinit {
        if let observer = sessionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Toast

    func toast(_ message: String) {
        toastMessage = message
    }

    // MARK: - 导航

    func navigate(to route: AppRoute) {
        navPath.append(route)
    }

    func popToRoot() {
        navPath = NavigationPath()
    }

    // MARK: - 登录失效

    func handleSessionExpired() {
        auth.logout()
        userInfo = nil
        agentLanding = false
        navPath = NavigationPath()
        toast("登录失效，请重新登录")
    }

    func logout() async {
        _ = try? await QuAPI.logout()
        auth.logout()
        userInfo = nil
        agentLanding = false
        navPath = NavigationPath()
    }

    // MARK: - 用户信息与字典

    var balance: Double { userInfo?.balance ?? 0 }
    /// 余额 < 3 元：广告系统暂停、新建与继续投放被拦。
    var isLowBalance: Bool { balance < 3 }

    func refreshUserInfo() async {
        guard auth.isLoggedIn else { return }
        do {
            let data = try await QuAPI.getUserInfo()
            if let dict = anyDict(data) {
                userInfo = UserInfo(dict)
            }
        } catch let error as APIError {
            if case .sessionExpired = error { return } // 已由通知统一处理
            // 首页加载失败不弹全屏错误，调用方用空态/重试处理；
            // 这里只记 toast，避免首页一进来就报错打断使用。
            if userInfo == nil {
                toast(error.localizedDescription)
            }
        } catch {
            if userInfo == nil {
                toast("加载用户信息失败，请稍后重试")
            }
        }
    }

    /// 投放类型 + 订单状态字典（首页筛选与新增投放共用）。
    func loadDictionariesIfNeeded() async {
        guard auth.isLoggedIn else { return }
        if putTypes.isEmpty {
            do {
                let data = try await QuAPI.getPutType()
                if let list = anyArray(data) {
                    putTypes = list.compactMap { anyDict($0) }.map(PutType.init)
                } else if let dict = anyDict(data), let list = anyArray(dict["list"]) {
                    putTypes = list.compactMap { anyDict($0) }.map(PutType.init)
                }
            } catch {
                // 字典加载失败不阻塞首页，筛选区缺字段就隐藏，调用方给重试入口。
            }
        }
        if listStatus.isEmpty {
            do {
                let data = try await QuAPI.getListStatus()
                if let list = anyArray(data) {
                    listStatus = list.compactMap { anyDict($0) }.map(TaskStatusItem.init)
                } else if let dict = anyDict(data), let list = anyArray(dict["list"]) {
                    listStatus = list.compactMap { anyDict($0) }.map(TaskStatusItem.init)
                }
            } catch {
                // 同上，缺字典就隐藏状态筛选。
            }
        }
    }

    /// 按 put_status 取服务端下发的状态文案与颜色；查不到时按审计硬编码的几个值兜底。
    func statusItem(for putStatus: Int?) -> TaskStatusItem? {
        guard let putStatus else { return nil }
        if let found = listStatus.first(where: { $0.value == String(putStatus) }) {
            return found
        }
        switch putStatus {
        case 11: return TaskStatusItem(["label": "余额不足3元", "value": "11"])
        case 2: return TaskStatusItem(["label": "排队中", "value": "2"])
        case 3: return TaskStatusItem(["label": "投放中", "value": "3"])
        case 7: return TaskStatusItem(["label": "暂停中", "value": "7"])
        default: return nil
        }
    }

    func putType(for type: String?) -> PutType? {
        guard let type else { return nil }
        return putTypes.first { $0.type == type }
    }

    /// 默认投放类型：名称含“碰一碰”的那项（真机默认“碰一碰拉新 热门”），
    /// 匹配不到取第一项；都没有返回 nil，调用方显示空态。
    var defaultPutType: PutType? {
        putTypes.first { $0.name.contains("碰一碰") } ?? putTypes.first
    }

    // MARK: - 免密登录

    /// 路由守卫逻辑：任何页带 ?key= 就先调 HelpUserpasswordFree。
    /// data 里有 token 直接保存；没有 token 但 getUserInfo 成功，
    /// 说明服务端靠 Cookie 落了登录态，标记 cookieAuth 后算登录成功。
    func secretLogin(key: String) async -> Bool {
        do {
            let data = try await QuAPI.helpUserPasswordFree(key: key)
            let dict = anyDict(data) ?? [:]
            if let token = anyString(dict["token"]), !token.isEmpty {
                _ = auth.applyLoginData(data)
                await refreshUserInfo()
                return true
            }
            // data 里没给 token：试一次 getUserInfo，看 Cookie 是否已生效。
            let info = try await QuAPI.getUserInfo()
            if let infoDict = anyDict(info) {
                auth.markCookieAuth()
                userInfo = UserInfo(infoDict)
                await loadDictionariesIfNeeded()
                return true
            }
            return false
        } catch {
            return false
        }
    }
}
