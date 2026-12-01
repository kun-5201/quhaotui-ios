import Foundation

/// 趣好推 API 错误。
enum APIError: LocalizedError {
    case network(Error)
    case httpStatus(Int)
    case httpStatusMessage(Int, String)
    case serverError(String)
    case invalidResponse
    /// code -2000：登录失效。调用方不要自己处理跳登录，
    /// QuAPI 会同时发 .quSessionExpired 通知，AppState 统一清登录态。
    case sessionExpired

    var errorDescription: String? {
        switch self {
        case .network(let error):
            return "网络请求失败：\(error.localizedDescription)"
        case .httpStatus(let code):
            return "服务器返回异常状态码 \(code)"
        case .httpStatusMessage(let code, let message):
            return message.isEmpty ? "服务器返回异常状态码 \(code)" : message
        case .serverError(let message):
            return message.isEmpty ? "服务器返回错误" : message
        case .invalidResponse:
            return "服务器返回的数据格式不对"
        case .sessionExpired:
            return "登录失效，请重新登录"
        }
    }
}

extension Notification.Name {
    /// 登录失效：QuAPI 在 code -2000 时发出，AppState 订阅后清登录态并跳登录页。
    static let quSessionExpired = Notification.Name("quSessionExpired")
}

/// 趣好推接口客户端。
///
/// 通信约定（GAP_AUDIT.md 第 1 节，站方 app.js 实测）：
/// - baseURL = 本站同源 https://helpuser.quhaotui.com
/// - POST 默认 Content-Type: application/x-www-form-urlencoded;charset=UTF-8
/// - 鉴权：请求头 token，值取登录后保存的 token；无 token 时不带该头
/// - 响应信封 {code, msg, data}；code 200 成功；code -2000 登录失效；
///   其他非 200 弹 msg
/// - 超时 5 秒（/PutTask/batchCreate 单独 30 秒）
enum QuAPI {
    static let siteBase = "https://helpuser.quhaotui.com"

    /// 登录后的 token：由 AuthStore 在登录/退出/启动时同步。
    static var token: String?

    /// 最近一次成功响应的服务端 msg（信封里 code==200 时的 msg）。
    /// 站方多处成功提示直接弹服务端原话（发短信验证码、提现、绑定密码等），
    /// 解信封时把 msg 存下，调用方 toast 时优先用它，空时再用通用文案。
    static var lastServerMessage: String?

    /// 表单编码用的严格字符集：urlQueryAllowed 会放过 `+`/`&`/`=`，
    /// 站方按 form 语义会把 `+` 当空格、把 `&`/`=` 当分隔符，
    /// 所以这里只放过字母数字和 -._~，其余全部 percent 编码。
    static let strictFormAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    static func formEncode(_ form: [String: String]) -> Data {
        let body = form
            .sorted { $0.key < $1.key }
            .map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: strictFormAllowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: strictFormAllowed) ?? value
                return "\(k)=\(v)"
            }
            .joined(separator: "&")
        return Data(body.utf8)
    }

    private static func makeRequest(
        url: URL,
        method: String,
        form: [String: String]? = nil,
        timeout: TimeInterval = 5
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "token")
        }
        if let form {
            request.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = formEncode(form)
        }
        return request
    }

    /// 解信封：返回 data 字段（可能是 dict / array / 数字 / 字符串 / 空）。
    /// code -2000 时发通知并抛 sessionExpired；其他非 200 抛 serverError(msg)。
    private static func decodeEnvelope(_ data: Data) throws -> Any {
        guard let json = try? JSONSerialization.jsonObject(with: data, options: [.allowFragments]) as? [String: Any] else {
            throw APIError.invalidResponse
        }
        let code = anyInt(json["code"])
        guard let code else { throw APIError.invalidResponse }
        if code == 200 {
            lastServerMessage = anyString(json["msg"])
            return json["data"] ?? NSNull()
        }
        if code == -2000 {
            NotificationCenter.default.post(name: .quSessionExpired, object: nil)
            throw APIError.sessionExpired
        }
        throw APIError.serverError(anyString(json["msg"]) ?? "")
    }

    private static func run(_ request: URLRequest) async throws -> Any {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw APIError.network(error)
        }
        guard let httpResponse = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard httpResponse.statusCode == 200 else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                .flatMap { anyString($0["msg"]) } ?? ""
            throw APIError.httpStatusMessage(httpResponse.statusCode, msg)
        }
        return try decodeEnvelope(data)
    }

    /// GET：query 拼在 URL 上（严格编码）。
    static func get(path: String, query: [String: String] = [:], timeout: TimeInterval = 5) async throws -> Any {
        var urlString = siteBase + path
        let items = query.filter { !$0.value.isEmpty }
        if !items.isEmpty {
            let qs = items.sorted { $0.key < $1.key }.map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: strictFormAllowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: strictFormAllowed) ?? value
                return "\(k)=\(v)"
            }.joined(separator: "&")
            urlString += "?" + qs
        }
        guard let url = URL(string: urlString) else { throw APIError.invalidResponse }
        return try await run(makeRequest(url: url, method: "GET", timeout: timeout))
    }

    /// POST 表单。
    static func postForm(path: String, form: [String: String] = [:], timeout: TimeInterval = 5) async throws -> Any {
        guard let url = URL(string: siteBase + path) else { throw APIError.invalidResponse }
        return try await run(makeRequest(url: url, method: "POST", form: form, timeout: timeout))
    }

    // MARK: - 登录 / 用户

    /// 密码登录或短信验证码登录（二选一，互斥删除另一字段）。
    /// 成功 data: {token, new_user, is_agent, is_inviter}；code 203 → 刷新图文验证码。
    static func login(form: [String: String]) async throws -> Any {
        try await postForm(path: "/Login/login", form: form)
    }

    static func agentLogin(mobile: String, password: String) async throws -> Any {
        try await postForm(path: "/Agent/login", form: ["mobile": mobile, "password": password])
    }

    static func getUserInfo() async throws -> Any {
        try await get(path: "/User/getUserInfo")
    }

    static func sendSmsCode(mobile: String, captchaCode: String, captchaKey: String, smsType: String = "register") async throws -> Any {
        try await postForm(path: "/Login/sendSmsCode", form: [
            "mobile": mobile, "captcha_code": captchaCode, "captcha_key": captchaKey, "smsType": smsType,
        ])
    }

    static func register(form: [String: String]) async throws -> Any {
        try await postForm(path: "/Login/register", form: form)
    }

    static func resetPwdSmsCode(mobile: String, captchaCode: String, captchaKey: String) async throws -> Any {
        try await postForm(path: "/Login/resetPwdSmsCode", form: [
            "mobile": mobile, "captcha_code": captchaCode, "captcha_key": captchaKey, "smsType": "register",
        ])
    }

    static func restPassword(oldPassword: String, password: String, passwordAgain: String) async throws -> Any {
        try await postForm(path: "/User/restPassword", form: [
            "old_password": oldPassword, "password": password, "password_again": passwordAgain,
        ])
    }

    static func bindPassword(password: String, passwordAgain: String) async throws -> Any {
        try await postForm(path: "/User/bindPassword", form: [
            "password": password, "password_again": passwordAgain,
        ])
    }

    static func resetPwdByMobile(form: [String: String]) async throws -> Any {
        try await postForm(path: "/Login/resetPwdByMobile", form: form)
    }

    /// 免密登录：GET ?key=。成功后 token 如何落地站方 JS 未写明（见 SPEC_DETAILS.md）：
    /// 先看 data 里有没有 token，有就直接用；没有就调一次 getUserInfo，
    /// 成功说明服务端已通过 Cookie 落了登录态（URLSession 会自动带 Cookie），
    /// 调用方据此判定登录成功。
    static func helpUserPasswordFree(key: String) async throws -> Any {
        try await get(path: "/Login/HelpUserpasswordFree", query: ["key": key])
    }

    /// 图文验证码：返回 data {image, key}。
    static func getCaptcha() async throws -> Any {
        // 站方验证码接口偶尔慢（云端浏览器实测首次打开曾超时），超时放宽到 15 秒，
        // 避免图还没回来就报获取失败；其他接口仍 5 秒。
        try await get(path: "/login/getCaptcha", timeout: 15)
    }

    static func logout() async throws -> Any {
        try await get(path: "/Login/logout")
    }

    // MARK: - 首页 / 投放任务 / 公共

    static func taskStatistics() async throws -> Any {
        try await get(path: "/User/taskStatistics")
    }

    static func putTaskList(
        page: Int, pageSize: Int = 10,
        startTime: String? = nil, endTime: String? = nil,
        listOrder: String? = nil, putStatus: String? = nil,
        keywords: String? = nil, type: String? = nil
    ) async throws -> Any {
        var query: [String: String] = ["page": String(page), "pageSize": String(pageSize)]
        if let startTime { query["record_start_time"] = startTime }
        if let endTime { query["record_end_time"] = endTime }
        if let listOrder { query["list_order"] = listOrder }
        if let putStatus { query["put_status"] = putStatus }
        if let keywords { query["keywords"] = keywords }
        if let type { query["type"] = type }
        return try await get(path: "/PutTask/list", query: query)
    }

    static func createPutTask(form: [String: String]) async throws -> Any {
        try await postForm(path: "/PutTask/create", form: form)
    }

    static func editPutTask(form: [String: String]) async throws -> Any {
        try await postForm(path: "/PutTask/edit", form: form)
    }

    static func inviteList(page: Int, pageSize: Int = 10) async throws -> Any {
        try await get(path: "/PutTask/inviteList", query: ["page": String(page), "pageSize": String(pageSize)])
    }

    /// 取消投放：status "0"。
    static func changeTaskStatus(id: String, status: String = "0") async throws -> Any {
        try await postForm(path: "/PutTask/changeTaskStatus", form: ["id": id, "status": status])
    }

    static func problemList() async throws -> Any {
        try await get(path: "/Public/getList")
    }

    static func getPutType() async throws -> Any {
        try await get(path: "/PutTask/getPutType")
    }

    /// 暂停投放（pause_status 0）/ 继续投放。
    static func pauseControl(id: String, pauseStatus: String) async throws -> Any {
        try await postForm(path: "/PutTask/pauseControl", form: ["id": id, "pause_status": pauseStatus])
    }

    static func getWaitRank(id: String, type: String, actionMoney: String, putTime: String) async throws -> Any {
        try await postForm(path: "/PutTask/getWaitRank", form: [
            "id": id, "type": type, "action_money": actionMoney, "put_time": putTime,
        ])
    }

    static func incrementLimit(id: String, limitNum: String) async throws -> Any {
        try await postForm(path: "/PutTask/incrementLimit", form: ["id": id, "limit_num": limitNum])
    }

    static func getListStatus() async throws -> Any {
        try await postForm(path: "/PutTask/getListStatus")
    }

    /// 加速投放（切到更高价的 CPA 档位）。
    static func speedUp(id: String, listOrder: String) async throws -> Any {
        try await postForm(path: "/PutTask/speedUp", form: ["id": id, "list_order": listOrder])
    }

    /// 优先抢量（CPC 竞价加价）。
    static func auction(id: String, actionMoney: String) async throws -> Any {
        try await postForm(path: "/PutTask/auction", form: ["id": id, "action_money": actionMoney])
    }

    /// 多任务检查：新建非 CPC 投放前调。返回 {multi, task_count}。
    static func checkMultiTask() async throws -> Any {
        try await get(path: "/PutTask/checkMultiTask")
    }

    /// 批量创建：超时 30 秒。返回 {errorNum, successNum, successLine[]}。
    static func batchCreate(form: [String: String]) async throws -> Any {
        try await postForm(path: "/PutTask/batchCreate", form: form, timeout: 30)
    }

    static func helpAdLists() async throws -> Any {
        try await get(path: "/public/helpAdLists")
    }

    static func adClickLog(slotId: String, adId: String, userId: String) async throws -> Any {
        try await get(path: "/Public/adClickLog", query: ["slotId": slotId, "adId": adId, "userId": userId])
    }

    static func getLinkConsume(page: Int, pageSize: Int = 20, id: String) async throws -> Any {
        try await get(path: "/PutTask/getLinkConsume", query: [
            "page": String(page), "pageSize": String(pageSize), "id": id,
        ])
    }

    static func getRegion() async throws -> Any {
        try await get(path: "/Public/getRegion")
    }

    // MARK: - 提现

    static func sendWithdrawSmsCode() async throws -> Any {
        try await postForm(path: "/User/sendWithdrawSmsCode", form: ["smsType": "withdraw"])
    }

    static func withdrawBalance(money: String, mobile: String, name: String, code: String, type: String) async throws -> Any {
        try await postForm(path: "/User/withdrawBalance", form: [
            "money": money, "mobile": mobile, "name": name, "code": code, "type": type,
        ])
    }

    static func withdrawRebatesAccount() async throws -> Any {
        try await get(path: "/User/withdrawRebatesAccount")
    }

    static func addRebatesAccount(name: String, account: String) async throws -> Any {
        try await postForm(path: "/User/addRebatesAccount", form: [
            "name": name, "rebate_account": account, "is_default": "1",
        ])
    }

    static func editRebatesAccount(id: String, name: String, account: String) async throws -> Any {
        try await postForm(path: "/User/editRebatesAccount", form: [
            "id": id, "name": name, "rebate_account": account, "is_default": "1",
        ])
    }

    static func delRebatesAccount(id: String) async throws -> Any {
        try await postForm(path: "/User/delRebatesAccount", form: ["id": id])
    }

    // MARK: - 充值

    static func getRechargeInfo() async throws -> Any {
        try await get(path: "/Recharge/getRechargeInfo")
    }

    static func createRecharge(moneyId: String, payType: String) async throws -> Any {
        try await postForm(path: "/Recharge/createRecharge", form: ["moneyId": moneyId, "payType": payType])
    }

    static func createCustomRecharge(money: String, payType: String) async throws -> Any {
        try await postForm(path: "/Recharge/createCustomRecharge", form: ["money": money, "payType": payType])
    }

    static func consumeRecord(page: Int, pageSize: Int = 20, startTime: String? = nil, endTime: String? = nil) async throws -> Any {
        var query: [String: String] = ["page": String(page), "pageSize": String(pageSize)]
        if let startTime { query["startTime"] = startTime }
        if let endTime { query["endTime"] = endTime }
        return try await get(path: "/Recharge/consumeRecord", query: query)
    }

    static func getPayStatus(id: String) async throws -> Any {
        try await get(path: "/Recharge/getPayStatus", query: ["id": id])
    }

    // MARK: - 代理 / 统计

    static func agentTopData(keyword: String = "", start: String = "", end: String = "") async throws -> Any {
        try await get(path: "/Agent/TopData", query: ["keyword": keyword, "start": start, "end": end])
    }

    static func agentList(keyword: String = "", start: String = "", end: String = "", type: String = "", page: Int = 1, pageSize: Int = 10) async throws -> Any {
        try await get(path: "/Agent/list", query: [
            "keyword": keyword, "start": start, "end": end, "type": type,
            "page": String(page), "page_size": String(pageSize),
        ])
    }

    static func agentListInfo(keyword: String = "", start: String = "", end: String = "", linkId: String) async throws -> Any {
        try await get(path: "/Agent/listInfo", query: [
            "keyword": keyword, "start": start, "end": end, "link_id": linkId,
        ])
    }

    /// 报表下载：站方用 window.open 直接打开，不走 axios、不带 token 头。
    /// 这里同样不用 token 头，只用 URLSession 下载，返回文件数据与建议文件名。
    static func agentDownload(keyword: String = "", start: String = "", end: String = "", type: String) async throws -> (Data, String?) {
        var items: [String: String] = ["keyword": keyword, "start": start, "end": end, "type": type]
        // 站方自拼 URL 编码：%、+、空格、/、?、&、=、# 分别编成
        // %25/%2B/%20/%2F/%3F/%26/%3D/%23 —— strictFormAllowed 正好只放过
        // 字母数字和 -._~，其余全编码，与站方做法一致。
        let qs = items.sorted { $0.key < $1.key }.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: strictFormAllowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: strictFormAllowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        items = [:]
        _ = items
        guard let url = URL(string: siteBase + "/Agent/download?" + qs) else { throw APIError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw APIError.network(error)
        }
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            throw APIError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let filename = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
        return (data, filename)
    }
}

// MARK: - 宽松 JSON 取值（服务端数字常以字符串下发，字段缺失是常态）

/// 任意 JSON 值 → 字符串。
func anyString(_ value: Any?) -> String? {
    switch value {
    case let s as String:
        return s
    case let n as NSNumber:
        return n.stringValue
    case let i as Int:
        return String(i)
    case let d as Double:
        return String(d)
    default:
        return nil
    }
}

/// 任意 JSON 值 → Double。
func anyDouble(_ value: Any?) -> Double? {
    switch value {
    case let d as Double:
        return d
    case let n as NSNumber:
        return n.doubleValue
    case let s as String:
        return Double(s)
    case let i as Int:
        return Double(i)
    default:
        return nil
    }
}

/// 任意 JSON 值 → Int。
func anyInt(_ value: Any?) -> Int? {
    switch value {
    case let i as Int:
        return i
    case let n as NSNumber:
        return n.intValue
    case let d as Double:
        return Int(d)
    case let s as String:
        return Int(s)
    default:
        return nil
    }
}

/// 任意 JSON 值 → Bool。
func anyBool(_ value: Any?) -> Bool? {
    switch value {
    case let b as Bool:
        return b
    case let n as NSNumber:
        return n.boolValue
    case let s as String:
        return s == "1" || s.lowercased() == "true"
    case let i as Int:
        return i != 0
    default:
        return nil
    }
}

/// 任意 JSON 值 → 字典。
func anyDict(_ value: Any?) -> [String: Any]? {
    value as? [String: Any]
}

/// 任意 JSON 值 → 数组。
func anyArray(_ value: Any?) -> [Any]? {
    value as? [Any]
}
