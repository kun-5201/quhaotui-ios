import Foundation

// MARK: - 模型
//
// 全部按 GAP_AUDIT.md 第 2 节的接口返回形状建模，宽松解析：
// 服务端数字常以字符串下发、字段缺失是常态，所以全部字段 Optional，
// 用 anyString/anyDouble/anyInt 从 [String: Any] 里取；
// 响应 data 的完整字段只有渲染用到的被确认过，其余字段一律不编进模型、
// 不在界面上编假数据——缺字段就隐藏那块 UI。

/// 用户信息 GET /User/getUserInfo。
struct UserInfo {
    var userId: String?
    var mobile: String?
    var balance: Double?
    var totalExpend: Double?
    var totalPut: Int?
    var status: String?
    /// 客服二维码图 URL。
    var serviceQR: String?
    /// 加 QQ 群链接。
    var qqService: String?
    /// 已提现次数：提现页用于判断是否收 1% 手续费（>=3 时显示手续费提示）。
    var withdrawNum: Int?

    init(_ dict: [String: Any]) {
        userId = anyString(dict["user_id"])
        mobile = anyString(dict["mobile"])
        balance = anyDouble(dict["balance"])
        totalExpend = anyDouble(dict["total_expend"])
        totalPut = anyInt(dict["total_put"])
        status = anyString(dict["status"])
        serviceQR = anyString(dict["xht_customer_service"])
        qqService = anyString(dict["xht_qq_service"])
        withdrawNum = anyInt(dict["withdraw_num"])
    }

    /// 手机号掩码显示（站方首页只显示掩码后的手机号）。
    var maskedMobile: String {
        guard let mobile, mobile.count >= 7 else { return mobile ?? "未设置手机号" }
        let start = mobile.prefix(3)
        let end = mobile.suffix(4)
        return "\(start)****\(end)"
    }
}

/// 首页三数 GET /User/taskStatistics。
struct TaskStatistics {
    var today: Int = 0
    var processes: Int = 0
    var finish: Int = 0
    /// 余额不足致暂停时为 1，首页弹余额不足提示。
    var hasPauseTask: Bool = false

    init(_ dict: [String: Any]) {
        today = anyInt(dict["today"]) ?? 0
        processes = anyInt(dict["processes"]) ?? 0
        finish = anyInt(dict["finish"]) ?? 0
        hasPauseTask = anyInt(dict["has_pause_task"]) == 1 || anyBool(dict["has_pause_task"]) == true
    }
}

/// 投放类型 GET /PutTask/getPutType 单项。
/// 名称以服务端下发为准；真机实测 18 个类型（见 GAP_AUDIT.md 第 7 节），
/// 默认“碰一碰拉新 热门”——App 里按名称含“碰一碰”匹配默认项，匹配不到取第一项。
struct PutType: Hashable {
    var type: String
    var name: String
    var across: String?
    /// 计费方式 → put_type：1=CPA / 2=CPC（SPEC §0.1，审计写反了，以此为准）。
    var billingMethod: String?
    /// CPC 默认单价。
    var cpcPutMoney: Double?
    var cpcPutNum: Double?
    /// CPC 当前竞价值。
    var cpcAuction: Double?
    /// CPA 加速档位。
    var cpaOptions: [CpaOption] = []
    /// "1" 可投当天 / "2" 否。
    var isTodayPut: String?
    /// 是否要投放时间范围。
    var isDate: String?
    var defaultDeliver: String?
    /// 排队阈值：排队数 wait 与它比较，决定显示“等待时间较短”还是“等待时间长”。
    var queueNumNotice: Double?
    /// 类型选项上的角标文字（如“热门”）。
    var cornerMark: String?
    /// 类型说明标题，有值时显示在链接输入框右上角（蓝色小字），点击查常见问题。
    var title: String?
    /// 与 title 配对：点击标题时按 id==fun_push_id 找问题并跳问题详情页。
    var funPushId: String?
    var raw: [String: String] = [:]

    struct CpaOption: Hashable {
        var name: String?
        var money: Double?
        var listOrder: String?
    }

    init(_ dict: [String: Any]) {
        type = anyString(dict["type"]) ?? ""
        name = anyString(dict["name"]) ?? ""
        across = anyString(dict["across"])
        billingMethod = anyString(dict["billing_method"])
        cpcPutMoney = anyDouble(dict["cpc_put_money"])
        cpcPutNum = anyDouble(dict["cpc_put_num"])
        cpcAuction = anyDouble(dict["cpc_auction"])
        if let options = anyArray(dict["cpa_put_money"]) {
            cpaOptions = options.compactMap { anyDict($0) }.map { d in
                CpaOption(
                    name: anyString(d["name"]),
                    money: anyDouble(d["money"]),
                    listOrder: anyString(d["list_order"])
                )
            }
        }
        isTodayPut = anyString(dict["is_today_put"])
        isDate = anyString(dict["is_date"])
        defaultDeliver = anyString(dict["default_deliver"])
        queueNumNotice = anyDouble(dict["queue_num_notice"])
        cornerMark = anyString(dict["corner_mark"])
        title = anyString(dict["title"])
        funPushId = anyString(dict["fun_push_id"])
        for (key, value) in dict {
            if let s = anyString(value) { raw[key] = s }
        }
    }

    /// 是否 CPC：billing_method → put_type，代码是 1=CPA、2=CPC
    ///（SPEC_DETAILS.md §0.1 纠正了审计写反的映射）。
    var isCPC: Bool { billingMethod == "2" }
    /// 是否 CPA：billing_method 1。
    var isCPA: Bool { billingMethod == "1" }
    /// 是否生活号类型（type 60/64：要填 home_url）。
    var needsHomeURL: Bool { type == "60" || type == "64" }
    /// 是否地区类型（type 76：要选投放地区）。
    var needsRegion: Bool { type == "76" }

    func hash(into hasher: inout Hasher) {
        hasher.combine(type)
        hasher.combine(name)
    }

    static func == (lhs: PutType, rhs: PutType) -> Bool {
        lhs.type == rhs.type && lhs.name == rhs.name
    }
}

/// 订单状态字典 POST /PutTask/getListStatus 单项。
struct TaskStatusItem: Hashable {
    var label: String
    var value: String
    var bgColor: String?
    var color: String?

    init(_ dict: [String: Any]) {
        label = anyString(dict["label"]) ?? ""
        value = anyString(dict["value"]) ?? ""
        bgColor = anyString(dict["bg_color"])
        color = anyString(dict["color"])
    }
}

/// 投放历史 GET /PutTask/list 单项。
/// 字段含义以服务端下发为准；前端只硬编码了 put_status 11（余额不足 3 元）、
/// 2（排队）、3（投放中）、7（暂停中）几个状态的特殊显示，其余状态文案与颜色
/// 一律取 getListStatus 下发的字典。
struct TaskItem: Hashable {
    var id: String
    var name: String?
    var type: String?
    var typeName: String?
    var putStatus: Int?
    /// 计费类型：1=CPA、2=CPC（SPEC §0.1）。
    var putType: String?
    /// 类型是否在架：1 在架，其他值时显示“(已下架)”且禁用编辑/再来一单/暂停等操作。
    var typeStatus: Int?
    var putDate: String?
    var recordTime: String?
    var putTime: String?
    var endTime: String?
    /// 投放速度文案（均速/加速）。
    var speedText: String?
    var listOrder: String?
    /// CPA 单价（显示“CPA单价：￥”）。
    var cpaMoney: Double?
    /// CPC 单价（显示“CPC单价：￥”）。
    var cpcMoney: Double?
    /// CPC 原价；有竞价时以删除线显示。
    var cpcPutMoney: Double?
    /// CPC 单价（兼容旧字段名，与 cpcMoney 同义）。
    var unitPrice: Double?
    var cpcAuction: Double?
    /// >0 且 put_status 不为 6/9 时卡片右上角显示“优先抢量中”绿标。
    var cpcAuctionNum: Double?
    var todayClick: Int?
    var todayMoney: Double?
    var totalClick: Int?
    var totalMoney: Double?
    var dayLimitNum: Int?
    var todayClickNum: Int?
    /// 排队人数（put_status 2 时显示）。
    var waitCount: Int?
    /// 排队阈值（优先抢量弹窗里与 wait 比较）。
    var queueNumNotice: Double?
    /// CPA 分支进度条百分比（0–1 之间的小数）。
    var progressValue: Double?
    /// put_status 为 1/2 时与之共同决定是否显示“加速投放”按钮。
    var showSpeedUp: Bool?
    /// 编辑回填用（控制链接输入框禁用与取消投放按钮显示）。
    var statusRaw: Int?
    var url: String?
    var homeURL: String?
    /// 投放数量（次/天）。
    var limitNum: Int?
    /// 完整原始字段（编辑/再次投放时回填表单用）。
    var raw: [String: Any] = [:]

    init(_ dict: [String: Any]) {
        id = anyString(dict["id"]) ?? anyString(dict["put_id"]) ?? ""
        name = anyString(dict["name"]) ?? anyString(dict["ad_name"])
        type = anyString(dict["type"])
        typeName = anyString(dict["type_name"]) ?? anyString(dict["put_type_name"]) ?? anyString(dict["put_name"])
        putStatus = anyInt(dict["put_status"]) ?? anyInt(dict["status"])
        putType = anyString(dict["put_type"])
        typeStatus = anyInt(dict["type_status"])
        putDate = anyString(dict["put_date"]) ?? anyString(dict["date"])
        recordTime = anyString(dict["record_time"])
        putTime = anyString(dict["put_time"])
        endTime = anyString(dict["end_time"])
        speedText = anyString(dict["list_order_str"]) ?? anyString(dict["speed_str"])
        listOrder = anyString(dict["list_order"])
        cpaMoney = anyDouble(dict["cpa_money"])
        cpcMoney = anyDouble(dict["cpc_money"])
        cpcPutMoney = anyDouble(dict["cpc_put_money"])
        unitPrice = cpcMoney ?? cpaMoney ?? anyDouble(dict["unit_price"]) ?? anyDouble(dict["price"])
        cpcAuction = anyDouble(dict["cpc_auction"])
        cpcAuctionNum = anyDouble(dict["cpc_auction_num"])
        todayClick = anyInt(dict["today_click_num"]) ?? anyInt(dict["today_click"])
        todayMoney = anyDouble(dict["today_money"]) ?? anyDouble(dict["today_consume"])
        totalClick = anyInt(dict["total_click_num"]) ?? anyInt(dict["click_num"])
        totalMoney = anyDouble(dict["total_money"]) ?? anyDouble(dict["consume"])
        dayLimitNum = anyInt(dict["day_limit_num"]) ?? anyInt(dict["limit_num"])
        todayClickNum = anyInt(dict["today_click_num"])
        waitCount = anyInt(dict["wait_count"])
        queueNumNotice = anyDouble(dict["queue_num_notice"])
        progressValue = anyDouble(dict["progress"])
        showSpeedUp = anyBool(dict["show_speed_up"])
        statusRaw = anyInt(dict["status"])
        url = anyString(dict["url"]) ?? anyString(dict["link"])
        homeURL = anyString(dict["home_url"])
        limitNum = anyInt(dict["limit_num"])
        raw = dict
    }

    /// 是否 CPA（put_type 1）。
    var isCPA: Bool { putType == "1" }
    /// 是否 CPC（put_type 2）。
    var isCPC: Bool { putType == "2" }

    /// 投放进度：CPA 用服务端 progress（0–1）；CPC 用 today_click_num / day_limit_num。
    var progress: Double {
        if isCPA, let p = progressValue { return min(1, max(0, p)) }
        guard let total = dayLimitNum, total > 0, let done = todayClickNum else { return 0 }
        return min(1, Double(done) / Double(total))
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    static func == (lhs: TaskItem, rhs: TaskItem) -> Bool { lhs.id == rhs.id }
}

/// 资金明细 GET /Recharge/consumeRecord 单项。
struct ConsumeRecord: Identifiable {
    var id: String { "\(type.map(String.init) ?? "")-\(createTime ?? "")-\(correlationId ?? "")" }
    var type: Int?
    var typeStr: String?
    var money: Double?
    var createTime: String?
    var correlationId: String?
    var clickNum: Int?
    var cpcUnitPrice: Double?

    init(_ dict: [String: Any]) {
        type = anyInt(dict["type"])
        typeStr = anyString(dict["type_str"])
        money = anyDouble(dict["money"])
        createTime = anyString(dict["create_time"])
        correlationId = anyString(dict["correlation_id"])
        clickNum = anyInt(dict["click_num"])
        cpcUnitPrice = anyDouble(dict["cpc_unit_price"])
    }
}

/// 按日消耗 GET /PutTask/getLinkConsume 单项。
struct LinkConsumeItem: Identifiable {
    var id: String { dayTime ?? UUID().uuidString }
    var dayTime: String?
    var money: Double?
    var clickNum: Int?

    init(_ dict: [String: Any]) {
        dayTime = anyString(dict["day_time"])
        money = anyDouble(dict["money"])
        clickNum = anyInt(dict["click_num"])
    }
}

/// 提现账号 GET /User/withdrawRebatesAccount 单项。
struct RebateAccount: Identifiable, Hashable {
    var id: String
    var account: String?
    var name: String?
    var isDefault: Bool

    init(_ dict: [String: Any]) {
        id = anyString(dict["id"]) ?? ""
        account = anyString(dict["rebate_account"])
        name = anyString(dict["name"])
        isDefault = anyInt(dict["is_default"]) == 1 || anyBool(dict["is_default"]) == true
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    static func == (lhs: RebateAccount, rhs: RebateAccount) -> Bool { lhs.id == rhs.id }
}

/// 邀请好友 GET /PutTask/inviteList 单项。
struct InviteFriend: Identifiable {
    var id: String { mobile ?? UUID().uuidString }
    var mobile: String?
    var rebate: Double?
    /// 已返利 ￥N 或「待消费」。
    var rebateText: String?

    init(_ dict: [String: Any]) {
        mobile = anyString(dict["mobile"]) ?? anyString(dict["phone"])
        // 好友行实际用 total_rebate 字段（SPEC §6），rebate/rebate_money 作兼容。
        rebate = anyDouble(dict["total_rebate"]) ?? anyDouble(dict["rebate"]) ?? anyDouble(dict["rebate_money"])
        rebateText = anyString(dict["rebate_str"]) ?? anyString(dict["status_str"])
    }
}

/// 常见问题 GET /Public/getList 单项。
/// 标题以服务端返回为准，不要把真机看到的 31 个标题写死成唯一数据源。
struct ProblemItem: Identifiable, Hashable {
    var id: String
    var title: String
    var content: String

    init(_ dict: [String: Any]) {
        id = anyString(dict["id"]) ?? ""
        title = anyString(dict["title"]) ?? ""
        content = anyString(dict["content"]) ?? ""
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    static func == (lhs: ProblemItem, rhs: ProblemItem) -> Bool { lhs.id == rhs.id }
}

/// 充值信息 GET /Recharge/getRechargeInfo。
struct RechargeInfo {
    struct MoneyOption: Identifiable, Hashable {
        var id: String
        var price: Double?
    }
    struct PayType: Identifiable, Hashable {
        var id: String
        var title: String?
        var image: String?
    }
    var moneyOptions: [MoneyOption] = []
    var payTypes: [PayType] = []

    init(_ dict: [String: Any]) {
        if let list = anyArray(dict["rechargeMoney"]) {
            moneyOptions = list.compactMap { anyDict($0) }.map {
                MoneyOption(id: anyString($0["id"]) ?? "", price: anyDouble($0["price"]))
            }
        }
        if let list = anyArray(dict["payType"]) {
            payTypes = list.compactMap { anyDict($0) }.map {
                PayType(
                    id: anyString($0["id"]) ?? "",
                    title: anyString($0["title"]),
                    image: anyString($0["image"])
                )
            }
        }
    }
}

/// 统计总览 GET /Agent/TopData。
struct AgentTopData {
    var createCount: Int = 0
    var waitCount: Int = 0
    var putCount: Int = 0
    var completeCount: Int = 0
    var clickCount: Int = 0
    var flowConsume: Double = 0
    var ratioCreateCount: String?
    var ratioCompleteCount: String?
    var ratioClickCount: String?
    var ratioFlowConsume: String?

    init(_ dict: [String: Any]) {
        createCount = anyInt(dict["create_count"]) ?? 0
        waitCount = anyInt(dict["wait_count"]) ?? 0
        putCount = anyInt(dict["put_count"]) ?? 0
        completeCount = anyInt(dict["complete_count"]) ?? 0
        clickCount = anyInt(dict["click_count"]) ?? 0
        flowConsume = anyDouble(dict["flow_consume"]) ?? 0
        ratioCreateCount = anyString(dict["ratio_create_count"])
        ratioCompleteCount = anyString(dict["ratio_complete_count"])
        ratioClickCount = anyString(dict["ratio_click_count"])
        ratioFlowConsume = anyString(dict["ratio_flow_consume"])
    }
}

/// 统计表格 GET /Agent/list 单项。
struct AgentRow: Identifiable {
    var id: String
    var name: String?
    var createTime: String?
    var putNum: Int?
    var clickFlow: Int?
    var consumeFlow: Double?
    var putStatusStr: String?

    init(_ dict: [String: Any]) {
        id = anyString(dict["id"]) ?? ""
        name = anyString(dict["name"])
        createTime = anyString(dict["create_time"])
        putNum = anyInt(dict["put_num"])
        clickFlow = anyInt(dict["click_flow"])
        consumeFlow = anyDouble(dict["consume_flow"])
        putStatusStr = anyString(dict["put_status_str"])
    }
}

/// 统计明细弹窗 GET /Agent/listInfo 单项。
struct AgentDetailRow: Identifiable {
    var id: String { createTime ?? UUID().uuidString }
    var createTime: String?
    var clickNum: Int?
    var money: Double?

    init(_ dict: [String: Any]) {
        createTime = anyString(dict["create_time"])
        clickNum = anyInt(dict["click_num"])
        money = anyDouble(dict["money"])
    }
}

/// 地区 GET /Public/getRegion 单项（形状未完全确认，宽松取 name/code）。
struct RegionItem: Identifiable, Hashable {
    var id: String
    var name: String
    var code: String

    init(_ dict: [String: Any]) {
        code = anyString(dict["code"]) ?? anyString(dict["city_code"]) ?? anyString(dict["id"]) ?? ""
        name = anyString(dict["name"]) ?? anyString(dict["city_name"]) ?? code
        id = code
    }
}

/// 首页广告弹窗 GET /public/helpAdLists 单项。
struct HelpAd: Identifiable {
    var id: String { "\(slotId)-\(adId)" }
    var slotId: String
    var adId: String
    var extraData: String?
    var url: String?
    var path: String?
    var imageURL: String?

    init(_ dict: [String: Any]) {
        var slot = ""
        var ad = ""
        if let slots = anyArray(dict["slots"]), let first = slots.first, let s = anyDict(first) {
            if let pivot = anyDict(s["pivot"]) {
                slot = anyString(pivot["slot_id"]) ?? ""
                ad = anyString(pivot["ad_id"]) ?? ""
            }
            imageURL = anyString(s["image"]) ?? anyString(s["img"]) ?? anyString(s["cover"])
        }
        slotId = slot
        adId = ad
        extraData = anyString(dict["extra_data"])
        url = anyString(dict["url"])
        path = anyString(dict["path"])
        if imageURL == nil { imageURL = anyString(dict["image"]) ?? anyString(dict["img"]) }
    }
}

/// 图文验证码 GET /login/getCaptcha 的 data。
struct CaptchaData {
    var image: String
    var key: String

    init(_ dict: [String: Any]) {
        image = anyString(dict["image"]) ?? ""
        key = anyString(dict["key"]) ?? ""
    }
}
