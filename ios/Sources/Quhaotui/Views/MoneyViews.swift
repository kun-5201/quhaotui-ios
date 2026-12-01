import SwiftUI
import UIKit

// MARK: - 钱相关页面
//
// 接口依据：GAP_AUDIT.md 3.5 / 3.6 / 3.7 / 3.8 / 3.9 / 3.15，
// 原始分块 695（充值）、882（充值成功）、891（明细）、
// 356（提现）、615（提现账号）、866（邀请）。
// 全部金额：余额/消耗类 fmt3，提现预计到账 fmt2。
// 错误一律 appState.toast，code -2000 由全局通知统一处理。

/// 金额去掉无意义的尾零显示（充值档位/合计用，如 100、0.02）。
private func plainMoney(_ value: Double) -> String {
    if value == value.rounded() {
        return String(format: "%.0f", value)
    }
    return String(format: "%.2f", value)
}

private func dateString(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
}

// MARK: - 充值 /recharge

struct RechargeView: View {
    @EnvironmentObject var appState: AppState

    @State private var info: RechargeInfo?
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var selectedIndex: Int?
    @State private var customText = ""
    @State private var isSubmitting = false
    @State private var payURL: URL?
    @State private var showPay = false
    /// 支付链接里带出的 pay_id（若有）：Safari 关闭后凭它进 PaySuccessView 轮询。
    /// pay_id 的生成方式站方 JS 未写明（SPEC §12.25），所以只从 payUrl 的
    /// query 里认，不认就走余额比对兜底，不编一个假 id。
    @State private var pendingPayId: String?
    @State private var balanceBeforePay: Double = 0

    /// 合计：自定义金额优先（输入即清档位），否则选中档位的价。
    private var totalAmount: Double? {
        if !customText.isEmpty {
            return Double(customText)
        }
        guard let selectedIndex, let info, selectedIndex < info.moneyOptions.count else { return nil }
        return info.moneyOptions[selectedIndex].price
    }

    private var firstPayType: RechargeInfo.PayType? {
        info?.payTypes.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if isLoading {
                    LoadingStateView(message: "加载充值选项…")
                } else if let loadError {
                    ErrorStateView(message: loadError, retryTitle: "重新加载") {
                        Task { await load() }
                    }
                } else if info == nil || info!.moneyOptions.isEmpty || info!.payTypes.isEmpty {
                    // 真机核对第 10 条：服务端下发的档位或支付方式为空时显示空态，不留白屏。
                    EmptyStateView(message: "暂无充值选项")
                    Button("重新加载") {
                        Task { await load() }
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
                } else {
                    balanceCard
                    amountCard
                    payTypeCard
                    rulesCard
                    bottomBar
                }
            }
            .padding()
        }
        .navigationTitle("充值")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await appState.refreshUserInfo()
            await load()
        }
        .fullScreenCover(isPresented: $showPay) {
            if let payURL {
                SafariView(url: payURL) {
                    // 支付页关闭后的接续（SPEC §12.25：pay_id 生成方式未确认，
                    // 以 payUrl 里实际带出的为准；带不出时不编假 id，走余额比对）。
                    Task {
                        let before = balanceBeforePay
                        await appState.refreshUserInfo()
                        if let pid = pendingPayId, !pid.isEmpty {
                            appState.navigate(to: .paySuccess(payId: pid))
                        } else if appState.balance > before {
                            appState.toast("充值成功，当前余额￥\(fmt3(appState.balance))")
                        } else {
                            appState.toast("已返回 App，充值结果请在明细查看")
                        }
                        pendingPayId = nil
                    }
                }
            }
        }
    }

    private var balanceCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("账户余额(元)")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Text("￥\(fmt3(appState.balance))")
                .font(.title2)
                .fontWeight(.bold)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var amountCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("请选择充值金额")
                .font(.headline)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(Array((info?.moneyOptions ?? []).enumerated()), id: \.offset) { index, option in
                    Button {
                        selectedIndex = index
                        customText = ""
                    } label: {
                        Text("￥\(plainMoney(option.price ?? 0))")
                            .font(.subheadline)
                            .fontWeight(selectedIndex == index ? .semibold : .regular)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(selectedIndex == index ? Color.blue.opacity(0.12) : Color(.secondarySystemBackground))
                            .foregroundColor(selectedIndex == index ? .blue : .primary)
                            .cornerRadius(8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(selectedIndex == index ? Color.blue : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            TextField("自定义金额", text: $customText)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .onChange(of: customText) { _ in
                    // 自定义金额 1–9999 元，最长 4 位数字输入；输入即清档位选择。
                    let digits = customText.filter { $0.isNumber }
                    customText = String(digits.prefix(4))
                    if !customText.isEmpty {
                        selectedIndex = nil
                    }
                }
            HintText(text: "自定义金额 1–9999 元")
        }
    }

    private var payTypeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("支付方式：")
                .font(.headline)
            // 支付方式只展示（服务端下发，图标+标题），提交固定用第一个渠道，无渠道选择 UI。
            ForEach(info?.payTypes ?? []) { payType in
                HStack(spacing: 10) {
                    if let image = payType.image, !image.isEmpty, let url = URL(string: image) {
                        AsyncImage(url: url) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFit()
                            } else {
                                Image(systemName: "creditcard")
                                    .foregroundColor(.secondary)
                            }
                        }
                        .frame(width: 28, height: 28)
                    } else {
                        Image(systemName: "creditcard")
                            .foregroundColor(.secondary)
                            .frame(width: 28, height: 28)
                    }
                    Text(payType.title ?? "")
                        .font(.subheadline)
                }
            }
        }
    }

    private var rulesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("用户账户充值规则")
                .font(.headline)
            ForEach(rules, id: \.self) { rule in
                Text(rule)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var rules: [String] {
        [
            "1. 充值后，金额只可用于广告投放",
            "2. 若您的账户存在欠费，充值后我们会自动还清欠费部分",
            "3. 若充值未到账，您可以联系开放账号的运营处理",
            "4. 本平台为专业的广告流量投放服务平台，并非资金存储、理财或信用卡套现工具，严格禁止任何形式的信用卡套现、花呗套现、利用平台进行资金非法流转等行为，一经发现，平台将依法配合相关部门进行法律追责！",
            "5. 充值不可提现、不可转让",
        ]
    }

    private var bottomBar: some View {
        VStack(spacing: 12) {
            HStack {
                Text("合计：")
                    .font(.subheadline)
                Text("￥\(totalAmount.map { plainMoney($0) } ?? "0")")
                    .font(.title3)
                    .fontWeight(.bold)
                Spacer()
            }
            Button {
                Task { await submit() }
            } label: {
                Text(isSubmitting ? "提交中…" : "充值")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isSubmitting)
        }
    }

    private func load() async {
        isLoading = true
        loadError = nil
        do {
            let data = try await QuAPI.getRechargeInfo()
            guard let dict = anyDict(data) else { throw APIError.invalidResponse }
            info = RechargeInfo(dict)
        } catch {
            loadError = error.localizedDescription
            appState.toast(error.localizedDescription)
        }
        isLoading = false
    }

    /// 从 payUrl 的 query 里取 pay_id（键名按常见写法穷举；取不到返回 nil，
    /// 调用方走余额比对兜底，不编假 id）。
    private func extractPayId(from url: URL) -> String? {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        for key in ["pay_id", "payId", "payid", "order_id", "orderId", "out_trade_no", "trade_no", "id"] {
            if let value = items.first(where: { $0.name == key })?.value, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func submit() async {
        guard !isSubmitting else { return }
        guard let total = totalAmount, total > 0 else {
            appState.toast("请选择充值金额！")
            return
        }
        guard let payType = firstPayType else {
            appState.toast("暂无充值选项")
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let data: Any
            if let selectedIndex, let info, selectedIndex < info.moneyOptions.count {
                // 预设档位走 createRecharge。
                let option = info.moneyOptions[selectedIndex]
                data = try await QuAPI.createRecharge(moneyId: option.id, payType: payType.id)
            } else {
                // 自定义金额走 createCustomRecharge。
                guard total >= 1 else {
                    appState.toast("请输入大于0的自定义金额！")
                    return
                }
                data = try await QuAPI.createCustomRecharge(money: plainMoney(total), payType: payType.id)
            }
            let payUrl = anyDict(data).flatMap { anyString($0["payUrl"]) }
            guard let payUrl, !payUrl.isEmpty, let url = URL(string: payUrl) else {
                appState.toast("支付失败，请重试")
                return
            }
            // 站外 H5 支付：App 内 Safari 打开，不跳出 App，不用网页容器。
            // 先记下支付前余额与 payUrl 里可能带出的 pay_id，供关闭后接续用。
            balanceBeforePay = appState.balance
            pendingPayId = extractPayId(from: url)
            payURL = url
            showPay = true
        } catch {
            appState.toast(error.localizedDescription)
        }
    }
}

// MARK: - 充值成功 /paySuccess

struct PaySuccessView: View {
    @EnvironmentObject var appState: AppState

    var payId: String

    @State private var isSuccess = false
    @State private var countdown = 5
    @State private var errorMessage: String?
    @State private var pollNonce = 0

    var body: some View {
        VStack(spacing: 16) {
            if payId.isEmpty {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundColor(.orange)
                Text("缺少支付参数")
                    .font(.headline)
                Button("返回首页") {
                    appState.popToRoot()
                }
                .buttonStyle(.borderedProminent)
            } else if isSuccess {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 64))
                    .foregroundColor(.green)
                Text("充值成功")
                    .font(.title2)
                    .fontWeight(.bold)
                Text("\(countdown)秒后自动返回首页")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Button("立即返回首页") {
                    appState.popToRoot()
                }
                .buttonStyle(.borderedProminent)
            } else if let errorMessage {
                ErrorStateView(message: errorMessage, retryTitle: "重新查询") {
                    self.errorMessage = nil
                    pollNonce += 1
                }
            } else {
                ProgressView()
                Text("支付中...")
                    .font(.headline)
                Text("请稍候，正在确认支付结果")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("充值成功")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: pollNonce) {
            if payId.isEmpty {
                appState.toast("缺少支付参数")
                return
            }
            await runPolling()
        }
    }

    /// 每 2 秒轮询 getPayStatus；status=="1" 为支付成功，5 秒倒计时后回首页。
    /// 未确认：除 "1" 外的其他 status 取值站方 JS 未写明含义，
    /// 非 "1" 且有 status 值时继续轮询（支付可能还在确认中），
    /// 只有响应里完全没有 status 字段时才按查询失败处理。
    private func runPolling() async {
        while !isSuccess && errorMessage == nil && !Task.isCancelled {
            do {
                let data = try await QuAPI.getPayStatus(id: payId)
                let status = anyDict(data).flatMap { anyString($0["status"]) } ?? anyString(data)
                if status == "1" {
                    isSuccess = true
                    await runCountdown()
                    return
                } else if status == nil {
                    errorMessage = "查询支付状态失败"
                    appState.toast("查询支付状态失败")
                    return
                }
                // status 非 "1"：继续轮询。
            } catch {
                errorMessage = "网络错误，请稍后重试"
                appState.toast("网络错误，请稍后重试")
                return
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    private func runCountdown() async {
        countdown = 5
        while countdown > 0 && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            countdown -= 1
        }
        if !Task.isCancelled {
            appState.popToRoot()
        }
    }
}

// MARK: - 资金明细 /record

struct RecordView: View {
    @EnvironmentObject var appState: AppState

    @State private var records: [ConsumeRecord] = []
    @State private var page = 0
    @State private var totalCount = 0
    @State private var isLoadingFirst = true
    @State private var isLoadingMore = false
    @State private var loadError: String?
    @State private var loadMoreFailed = false
    @State private var startDate: Date?
    @State private var endDate: Date?

    private var hasMore: Bool {
        totalCount == 0 ? false : records.count < totalCount
    }

    private var startTime: String? { startDate.map(dateString) }
    private var endTime: String? { endDate.map(dateString) }

    var body: some View {
        VStack(spacing: 0) {
            topCard
            dateRow
            Divider()
            if isLoadingFirst {
                LoadingStateView(message: "加载明细…")
            } else if let loadError {
                ErrorStateView(message: loadError, retryTitle: "重新加载") {
                    Task { await loadFirst() }
                }
            } else if records.isEmpty {
                EmptyStateView(message: "暂无相关记录")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(records.enumerated()), id: \.offset) { index, record in
                            recordRow(record)
                                .onAppear {
                                    if index == records.count - 1 {
                                        Task { await loadMore() }
                                    }
                                }
                            Divider()
                        }
                        if isLoadingMore {
                            ProgressView()
                                .padding(.vertical, 16)
                        } else if loadMoreFailed {
                            Button("加载失败，点击重试") {
                                Task { await loadMore() }
                            }
                            .font(.footnote)
                            .foregroundColor(.blue)
                            .padding(.vertical, 16)
                        } else if !hasMore {
                            Text("没有更多了~")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .padding(.vertical, 16)
                        }
                    }
                }
            }
        }
        .navigationTitle("明细")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await appState.refreshUserInfo()
            await loadFirst()
        }
        .onChange(of: startDate) { _ in Task { await loadFirst() } }
        .onChange(of: endDate) { _ in Task { await loadFirst() } }
    }

    private var topCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("账户余额(元)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text("￥\(fmt3(appState.balance))")
                    .font(.title3)
                    .fontWeight(.bold)
            }
            Spacer()
            Button("充值") {
                appState.navigate(to: .recharge)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
    }

    private var dateRow: some View {
        HStack {
            Text("账户明细")
                .font(.headline)
            Spacer()
            DatePicker(
                "开始",
                selection: Binding(get: { startDate ?? Date() }, set: { startDate = $0 }),
                displayedComponents: .date
            )
            .labelsHidden()
            Text("至")
                .font(.footnote)
                .foregroundColor(.secondary)
            DatePicker(
                "结束",
                selection: Binding(get: { endDate ?? Date() }, set: { endDate = $0 }),
                displayedComponents: .date
            )
            .labelsHidden()
            if startDate != nil || endDate != nil {
                Button("清除") {
                    startDate = nil
                    endDate = nil
                }
                .font(.footnote)
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private func recordRow(_ record: ConsumeRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(record.typeStr ?? "")
                    .font(.subheadline)
                Spacer()
                let money = record.money ?? 0
                Text("\(money >= 0 ? "+" : "-")￥\(fmt3(abs(money)))")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(money >= 0 ? .green : .red)
            }
            if record.type == 12 {
                detailLine("ID：", record.correlationId ?? "")
                detailLine("时间：", record.createTime ?? "")
                detailLine("投放量：", record.clickNum.map(String.init) ?? "")
                detailLine("投放均价：", record.cpcUnitPrice.map { "￥\(fmt3($0))" } ?? "")
            } else {
                detailLine("时间：", record.createTime ?? "")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    private func detailLine(_ label: String, _ value: String) -> some View {
        HStack(spacing: 0) {
            Text(label)
                .font(.footnote)
                .foregroundColor(.secondary)
            Text(value)
                .font(.footnote)
        }
    }

    private func loadFirst() async {
        page = 0
        records = []
        totalCount = 0
        loadError = nil
        loadMoreFailed = false
        isLoadingFirst = true
        await loadNext(isFirst: true)
        isLoadingFirst = false
    }

    private func loadMore() async {
        guard !isLoadingFirst, !isLoadingMore, hasMore || page == 0 else { return }
        guard hasMore else { return }
        isLoadingMore = true
        await loadNext(isFirst: false)
        isLoadingMore = false
    }

    private func loadNext(isFirst: Bool) async {
        let nextPage = page + 1
        do {
            let data = try await QuAPI.consumeRecord(page: nextPage, pageSize: 20, startTime: startTime, endTime: endTime)
            guard let dict = anyDict(data) else { throw APIError.invalidResponse }
            let list = (anyArray(dict["list"]) ?? []).compactMap { anyDict($0) }.map(ConsumeRecord.init)
            totalCount = anyInt(dict["totalCount"]) ?? totalCount
            page = nextPage
            if isFirst {
                records = list
            } else {
                records.append(contentsOf: list)
            }
            loadMoreFailed = false
        } catch {
            if isFirst {
                loadError = error.localizedDescription
            } else {
                loadMoreFailed = true
            }
            appState.toast(error.localizedDescription)
        }
    }
}

// MARK: - 提现 /withdraw

struct WithdrawView: View {
    @EnvironmentObject var appState: AppState

    var mode: WithdrawMode

    @State private var moneyText = ""
    @State private var accountText = ""
    @State private var nameText = ""
    @State private var codeText = ""
    @State private var accounts: [RebateAccount] = []
    @State private var withdrawableRebate: Double?
    @State private var isSubmitting = false
    @State private var showRules = false
    @State private var showConfirm = false
    @StateObject private var smsCountdown = SmsCountdown()

    private var isRebate: Bool { mode == .rebate }

    /// 当前可用余额：余额提现取账户余额，返利提现取 inviteList 下发的可提取返利。
    private var availableBalance: Double {
        isRebate ? (withdrawableRebate ?? 0) : appState.balance
    }

    private var availableText: String {
        if isRebate && withdrawableRebate == nil {
            return "加载中…"
        }
        return "\(fmt3(availableBalance))元"
    }

    /// 预计到账：金额 −1%（fmt2）。
    /// 未确认：站方只在 userInfo.withdraw_num>=3（已提现 3 次及以上）且非返利提现时
    /// 才显示这行手续费文案，但 getUserInfo 返回里没有 withdraw_num 字段进模型，
    /// App 无法得知本次提现是否在前三次免费额度内，所以按任务要求金额一填就实时算出
    /// 扣 1% 后的预计到账；前三次免费时实际到账以服务端为准。
    private var estimatedArrival: Double? {
        guard let amount = Double(moneyText), amount > 0 else { return nil }
        return amount * 0.99
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                amountCard
                accountCard
                nameCard
                codeCard
                if let estimatedArrival {
                    Text("收取1%手续费，预计到账￥\(fmt2(estimatedArrival))，提现金额以实际到账金额为准")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button {
                    Task { await submitTapped() }
                } label: {
                    Text(isSubmitting ? "提交中…" : "提现")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSubmitting)
            }
            .padding()
        }
        .navigationTitle("提现")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("规则") { showRules = true }
            }
        }
        .sheet(isPresented: $showRules) {
            rulesSheet
        }
        .alert("是否确认提现", isPresented: $showConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认提现") {
                Task { await doSubmit() }
            }
        } message: {
            Text("提现后您的账户余额不足，广告费用广告将全部下架")
        }
        .task {
            await appState.refreshUserInfo()
            await loadRebateIfNeeded()
            await loadDefaultAccount()
        }
    }

    private var amountCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("提现金额")
                    .font(.headline)
                Spacer()
                Button {
                    showRules = true
                } label: {
                    Label("规则", systemImage: "info.circle")
                        .font(.footnote)
                }
            }
            HStack {
                Text("￥")
                    .font(.title3)
                TextField("请输入提现金额", text: $moneyText)
                    .keyboardType(.decimalPad)
            }
            .padding(10)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(8)
            Text("当前可用余额\(availableText)")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("输入到账支付宝账号")
                    .font(.headline)
                if accounts.isEmpty {
                    Button {
                        appState.navigate(to: .withdrawAccounts)
                    } label: {
                        Text("配置默认支付宝账号，避免每次输入")
                            .font(.footnote)
                    }
                }
            }
            TextField("请输入支付宝账号", text: $accountText)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    private var nameCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("输入支付宝账号实名")
                .font(.headline)
            TextField("请输入支付宝账号实名", text: $nameText)
                .textFieldStyle(.roundedBorder)
        }
    }

    private var codeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("输入短信验证码")
                    .font(.headline)
                if let mobile = appState.userInfo?.mobile, !mobile.isEmpty {
                    Text(appState.userInfo?.maskedMobile ?? mobile)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            HStack(spacing: 8) {
                TextField("请输入验证码", text: $codeText)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                Button(smsCountdown.buttonTitle) {
                    Task { await sendSmsCode() }
                }
                .font(.footnote)
                .buttonStyle(.bordered)
                .disabled(smsCountdown.isCounting)
            }
        }
    }

    private var rulesSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("提现规则说明")
                        .font(.headline)
                    // 站方：余额提现 4 条，返利提现只显示后 2 条。
                    ForEach(withdrawRules, id: \.self) { rule in
                        Text(rule)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding()
            }
            .navigationTitle("提现规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { showRules = false }
                }
            }
        }
    }

    private var withdrawRules: [String] {
        if isRebate {
            return [
                "1. 提现后预计5-10分钟内到账（如提现遇到高峰期，提现可能延迟，我们会在一个工作日内处理，请耐心等待）",
                "2. 提现金额将会以官方转账的形式直接发放到您的支付宝账户，请务必使用可正常收款的支付宝账号，以免造成提现失败",
            ]
        }
        return [
            "1. 单次提现金额最少为1元最多50元，每天最多提现一次",
            "2. 前三次免费提现，之后每次提现收取1%手续费；",
            "3. 提现后预计5-10分钟内到账（如提现遇到高峰期，提现可能延迟，我们会在一个工作日内处理，请耐心等待）",
            "4. 提现金额将会以官方转账的形式直接发放到您的支付宝账户，请务必使用可正常收款的支付宝账号，以免造成提现失败",
        ]
    }

    /// 返利提现时先取可提取返利（inviteList 第一页下发 withdrawable_rebate）。
    private func loadRebateIfNeeded() async {
        guard isRebate else { return }
        do {
            let data = try await QuAPI.inviteList(page: 1, pageSize: 10)
            if let dict = anyDict(data) {
                withdrawableRebate = anyDouble(dict["withdrawable_rebate"])
            }
        } catch {
            appState.toast(error.localizedDescription)
        }
    }

    /// 进页自动取默认提现账号（is_default 的那条，没有则第一条）填账号与实名。
    private func loadDefaultAccount() async {
        do {
            let data = try await QuAPI.withdrawRebatesAccount()
            let list = (anyArray(data) ?? []).compactMap { anyDict($0) }.map(RebateAccount.init)
            accounts = list
            if let chosen = list.first(where: { $0.isDefault }) ?? list.first {
                accountText = chosen.account ?? ""
                nameText = chosen.name ?? ""
            }
        } catch {
            appState.toast(error.localizedDescription)
        }
    }

    private func sendSmsCode() async {
        guard !smsCountdown.isCounting else { return }
        do {
            _ = try await QuAPI.sendWithdrawSmsCode()
            smsCountdown.start(seconds: 60)
            appState.toast(QuAPI.lastServerMessage ?? "发送成功")
        } catch {
            appState.toast(error.localizedDescription)
        }
    }

    /// 校验顺序：金额/账号/实名/验证码非空 → 金额 > 余额弹提示 →
    /// 提现后余额仍 ≥3 元直接提交，否则弹二次确认。
    private func submitTapped() async {
        if moneyText.trimmingCharacters(in: .whitespaces).isEmpty {
            appState.toast("请输入提现金额")
            return
        }
        if accountText.trimmingCharacters(in: .whitespaces).isEmpty {
            appState.toast("请输入支付宝账号")
            return
        }
        if nameText.trimmingCharacters(in: .whitespaces).isEmpty {
            appState.toast("请输入支付宝账号实名")
            return
        }
        if codeText.trimmingCharacters(in: .whitespaces).isEmpty {
            appState.toast("请输入短信验证码")
            return
        }
        guard let amount = Double(moneyText) else {
            appState.toast("请输入提现金额")
            return
        }
        if amount > availableBalance {
            appState.toast("提现金额不能大于账户余额")
            return
        }
        if availableBalance - amount >= 3 {
            await doSubmit()
        } else {
            showConfirm = true
        }
    }

    private func doSubmit() async {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let data = try await QuAPI.withdrawBalance(
                money: moneyText,
                mobile: accountText,
                name: nameText,
                code: codeText,
                type: isRebate ? "2" : "1"
            )
            // 成功提示优先用服务端原话（QuAPI.lastServerMessage），
            // 其次 data 是字符串时用它，都没有再用通用文案。
            appState.toast(QuAPI.lastServerMessage ?? anyString(data) ?? "提现成功")
            await appState.refreshUserInfo()
            if isRebate {
                await loadRebateIfNeeded()
            }
            moneyText = ""
            codeText = ""
        } catch {
            appState.toast(error.localizedDescription)
        }
    }
}

// MARK: - 提现账号 /withdrawUser

struct WithdrawAccountsView: View {
    @EnvironmentObject var appState: AppState

    @State private var accounts: [RebateAccount] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var showEditor = false
    @State private var editingAccount: RebateAccount?
    @State private var editorAccountText = ""
    @State private var editorNameText = ""
    @State private var isSaving = false
    @State private var deleteTarget: RebateAccount?
    @State private var showDeleteConfirm = false

    /// 已绑默认支付宝账号时默认项排第一。
    private var sortedAccounts: [RebateAccount] {
        accounts.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if isLoading {
                LoadingStateView(message: "加载提现账号…")
            } else if let loadError {
                ErrorStateView(message: loadError, retryTitle: "重新加载") {
                    Task { await load() }
                }
            } else if accounts.isEmpty {
                EmptyStateView(message: "暂无数据")
                Button("新增账号") {
                    openEditor(nil)
                }
                .buttonStyle(.borderedProminent)
            } else {
                List {
                    ForEach(sortedAccounts) { account in
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(account.account ?? "")
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                                HStack(spacing: 6) {
                                    Text(account.name ?? "")
                                        .font(.footnote)
                                        .foregroundColor(.secondary)
                                    if account.isDefault {
                                        Text("默认")
                                            .font(.caption)
                                            .fontWeight(.semibold)
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.blue)
                                            .cornerRadius(4)
                                    }
                                }
                            }
                            Spacer()
                            Button("编辑") {
                                openEditor(account)
                            }
                            .font(.footnote)
                            Button("删除") {
                                deleteTarget = account
                                showDeleteConfirm = true
                            }
                            .font(.footnote)
                            .foregroundColor(.red)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("提现账号")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if !accounts.isEmpty {
                    Button("新增账号") {
                        openEditor(nil)
                    }
                }
            }
        }
        .task {
            await load()
        }
        .sheet(isPresented: $showEditor) {
            editorSheet
        }
        .alert("警告", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {
                deleteTarget = nil
            }
            Button("删除", role: .destructive) {
                if let target = deleteTarget {
                    Task { await deleteAccount(target) }
                }
                deleteTarget = nil
            }
        } message: {
            Text("确定删除吗？")
        }
    }

    private var editorSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("请输入支付宝账号", text: $editorAccountText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("请输入支付宝实名", text: $editorNameText)
                } header: {
                    Text(editingAccount == nil ? "新增提现账号" : "编辑提现账号")
                }
            }
            .navigationTitle(editingAccount == nil ? "新增提现账号" : "编辑提现账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        showEditor = false
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        Task { await saveEditor() }
                    }
                    .disabled(isSaving)
                }
            }
        }
    }

    private func openEditor(_ account: RebateAccount?) {
        editingAccount = account
        editorAccountText = account?.account ?? ""
        editorNameText = account?.name ?? ""
        showEditor = true
    }

    private func load() async {
        isLoading = true
        loadError = nil
        do {
            let data = try await QuAPI.withdrawRebatesAccount()
            if let list = anyArray(data) {
                accounts = list.compactMap { anyDict($0) }.map(RebateAccount.init)
            } else if let dict = anyDict(data), let list = anyArray(dict["list"]) {
                accounts = list.compactMap { anyDict($0) }.map(RebateAccount.init)
            } else {
                throw APIError.invalidResponse
            }
        } catch {
            loadError = error.localizedDescription
            appState.toast(error.localizedDescription)
        }
        isLoading = false
    }

    /// 保存时 is_default 恒为 1（APIClient 里已写死）。
    private func saveEditor() async {
        guard !isSaving else { return }
        let account = editorAccountText.trimmingCharacters(in: .whitespaces)
        let name = editorNameText.trimmingCharacters(in: .whitespaces)
        if account.isEmpty {
            appState.toast("请输入支付宝账号")
            return
        }
        if name.isEmpty {
            appState.toast("请输入支付宝实名")
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            if let editingAccount {
                _ = try await QuAPI.editRebatesAccount(id: editingAccount.id, name: name, account: account)
                appState.toast("修改成功")
            } else {
                _ = try await QuAPI.addRebatesAccount(name: name, account: account)
                appState.toast("添加成功")
            }
            showEditor = false
            await load()
        } catch {
            appState.toast(error.localizedDescription)
        }
    }

    private func deleteAccount(_ account: RebateAccount) async {
        do {
            _ = try await QuAPI.delRebatesAccount(id: account.id)
            appState.toast("删除成功")
            await load()
        } catch {
            appState.toast(error.localizedDescription)
        }
    }
}

// MARK: - 邀请 /invite

struct InviteView: View {
    @EnvironmentObject var appState: AppState

    @State private var withdrawableRebate: Double?
    @State private var totalRebate: Double?
    @State private var friends: [InviteFriend] = []
    @State private var page = 0
    @State private var total = 0
    @State private var isLoadingFirst = true
    @State private var isLoadingMore = false
    @State private var loadError: String?
    @State private var loadMoreFailed = false
    @State private var showRules = false

    private var hasMore: Bool {
        total == 0 ? false : friends.count < total
    }

    var body: some View {
        VStack(spacing: 0) {
            if isLoadingFirst {
                LoadingStateView(message: "加载邀请信息…")
            } else if let loadError {
                ErrorStateView(message: loadError, retryTitle: "重新加载") {
                    Task { await loadFirst() }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        rebateCard
                        inviteCard
                        friendsCard
                    }
                    .padding()
                }
            }
        }
        .navigationTitle("邀请好友")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showRules) {
            rulesSheet
        }
        .task {
            await loadFirst()
        }
    }

    private var rebateCard: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("提取返利(元)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                HStack(spacing: 8) {
                    Text(fmt2(withdrawableRebate))
                        .font(.title3)
                        .fontWeight(.bold)
                    Button("提取") {
                        appState.navigate(to: .withdraw(.rebate))
                    }
                    .font(.footnote)
                    .buttonStyle(.borderedProminent)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("累计返利(元)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text(fmt2(totalRebate))
                    .font(.title3)
                    .fontWeight(.bold)
            }
        }
    }

    private var inviteCard: some View {
        HStack {
            Text("邀请好友")
                .font(.headline)
            Spacer()
            Button("复制邀请链接") {
                copyInviteLink()
            }
            .font(.subheadline)
            .buttonStyle(.bordered)
            Button("规则") {
                showRules = true
            }
            .font(.subheadline)
        }
    }

    private var friendsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("我的好友")
                .font(.headline)
            if friends.isEmpty {
                EmptyStateView(message: "没有更多了")
            } else {
                ForEach(Array(friends.enumerated()), id: \.offset) { index, friend in
                    HStack {
                        Image(systemName: "person.circle.fill")
                            .font(.title2)
                            .foregroundColor(.secondary)
                        Text(friend.mobile ?? "")
                            .font(.subheadline)
                        Spacer()
                        if let rebate = friend.rebate, rebate != 0 {
                            Text("已返利：￥\(fmt2(rebate))")
                                .font(.footnote)
                        } else if let rebateText = friend.rebateText, !rebateText.isEmpty {
                            Text(rebateText)
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        } else {
                            Text("待消费")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }
                    .onAppear {
                        if index == friends.count - 1 {
                            Task { await loadMore() }
                        }
                    }
                    Divider()
                }
                if isLoadingMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                } else if loadMoreFailed {
                    Button("加载失败，点击重试") {
                        Task { await loadMore() }
                    }
                    .font(.footnote)
                    .foregroundColor(.blue)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                } else if !hasMore {
                    Text("没有更多了")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
        }
    }

    private var rulesSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("邀请好友规则")
                        .font(.headline)
                    Text("1. 复制邀请链接发送给好友，好友通过链接注册即可添加为好友，注：一个用户只能被邀请成功一次；")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("2. 当好友在首次消费时，可以获得1元赏金；返利金额大于1元时可以提现到支付宝，每天最多可提取一次。")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
            }
            .navigationTitle("邀请好友规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { showRules = false }
                }
            }
        }
    }

    private func copyInviteLink() {
        guard let userId = appState.userInfo?.userId, !userId.isEmpty else {
            appState.toast("无法获取邀请链接，请稍后重试")
            return
        }
        let link = "\(QuAPI.siteBase)/#/home?inviteId=\(userId)"
        UIPasteboard.general.string = link
        appState.toast("复制成功")
    }

    private func loadFirst() async {
        page = 0
        friends = []
        total = 0
        loadError = nil
        loadMoreFailed = false
        isLoadingFirst = true
        await loadNext(isFirst: true)
        isLoadingFirst = false
    }

    private func loadMore() async {
        guard !isLoadingFirst, !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        await loadNext(isFirst: false)
        isLoadingMore = false
    }

    private func loadNext(isFirst: Bool) async {
        let nextPage = page + 1
        do {
            let data = try await QuAPI.inviteList(page: nextPage, pageSize: 10)
            guard let dict = anyDict(data) else { throw APIError.invalidResponse }
            if isFirst {
                withdrawableRebate = anyDouble(dict["withdrawable_rebate"])
                totalRebate = anyDouble(dict["rebate_rebate"])
            }
            // 未确认：inviteList 第一页用 total、翻页用 totalCount，两个字段都兼容。
            total = anyInt(dict["total"]) ?? anyInt(dict["totalCount"]) ?? total
            let list = (anyArray(dict["list"]) ?? []).compactMap { anyDict($0) }.map { itemDict -> InviteFriend in
                var friend = InviteFriend(itemDict)
                // 未确认：邀请页分块 866 用的是 total_rebate 字段，
                // Models 的 InviteFriend 只读 rebate / rebate_money，
                // 这里把 total_rebate 也补进 rebate，缺字段就不显示已返利。
                if friend.rebate == nil {
                    friend.rebate = anyDouble(itemDict["total_rebate"])
                }
                return friend
            }
            page = nextPage
            if isFirst {
                friends = list
            } else {
                friends.append(contentsOf: list)
            }
            loadMoreFailed = false
        } catch {
            if isFirst {
                loadError = error.localizedDescription
            } else {
                loadMoreFailed = true
            }
            appState.toast(error.localizedDescription)
        }
    }
}
