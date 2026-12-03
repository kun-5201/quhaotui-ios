import SwiftUI
import UIKit

// MARK: - 首页 /home（投放者后台形态）
//
// 依据：GAP_AUDIT.md 第 3.3 节 + 第 7 节真机核对，SPEC_DETAILS.md §0.1、§3、§9
//（SPEC 优先级高于审计；其中 §0.1 纠正审计写反的映射：put_type 1=CPA、2=CPC）。
// 字段细节核对自 site/chunks/381.4610109b.js（首页）与 961.0214d14d.js（接口层）。
// 推广者首页（签到/领现金/推广任务）不在本站包里，不做。
//
// 数字格式：首页数字 ≥1000 按 K 格式化（1500→1.5K，2000→2K），不是万；
// 金额类保留 3 位小数。
//
// 验收红线：
// - 每个接口都是真实调用，失败时在界面上如实提示是哪个接口、为什么，
//   带重试入口；绝不静默藏起来、不吞错误（code -2000 由全局通知统一处理，
//   这里不重复弹登录失效）。
// - 缺字段就隐藏对应 UI，不编假数据、不编头像 URL、不编状态文案。
// - 不用内嵌网页视图；站外跳转一律走 SafariView。

@MainActor
struct HomeView: View {
    @EnvironmentObject var appState: AppState

    // MARK: - 加载状态

    @State private var stats: TaskStatistics?
    @State private var statsError: String?
    @State private var userInfoFailed = false
    @State private var dictLoadAttempted = false

    @State private var tasks: [TaskItem] = []
    @State private var totalCount = 0
    @State private var page = 1
    @State private var lastPageCount = 0
    @State private var isLoadingList = false
    @State private var isLoadingMore = false
    @State private var listError: String?

    // MARK: - 筛选状态（日期默认当天）

    @State private var startDate: Date? = Calendar.current.startOfDay(for: Date())
    @State private var endDate: Date? = Calendar.current.startOfDay(for: Date())
    @State private var quickDate: String? = "今日"
    @State private var keywords = ""
    @State private var filtersReady = false
    @State private var listOrder = ""
    @State private var selectedStatus = ""
    @State private var selectedType = ""

    // MARK: - 弹窗 / 抽屉

    @State private var activeSheet: ActiveSheet?
    @State private var alertData: AlertData?
    @State private var ads: [HelpAd] = []
    @State private var didShowPauseAlert = false

    // MARK: - 自定义头像与名称（v1.0.6，本机存储）

    @AppStorage(ProfileStore.displayNameKey) private var displayName = ""
    @AppStorage(ProfileStore.avatarVersionKey) private var avatarVersion = 0
    @State private var headerAvatar: UIImage?

    private var hasMore: Bool {
        if totalCount > 0 { return tasks.count < totalCount }
        return lastPageCount == 10 && !tasks.isEmpty
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                headerSection
                balanceSection
                quickEntriesSection
                statsSection
                historyHeaderSection
                filterSection
                listSection
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .refreshable { await initialLoad() }
        .task { await initialLoad() }
        .task(id: avatarVersion) {
            headerAvatar = ProfileStore.loadAvatar()
        }
        .task(id: keywords) {
            guard filtersReady else { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await reloadList()
        }
        .onChange(of: listOrder) { _ in Task { await reloadList() } }
        .onChange(of: selectedStatus) { _ in Task { await reloadList() } }
        .onChange(of: selectedType) { _ in Task { await reloadList() } }
        .onChange(of: startDate) { _ in Task { await reloadList() } }
        .onChange(of: endDate) { _ in Task { await reloadList() } }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .settings:
                SettingsSheetView(
                    onOpenService: { activeSheet = .service },
                    onOpenProfile: { activeSheet = .profile }
                )
            case .profile:
                ProfileEditView()
            case .service:
                ServiceSheetView(onOpenURL: { url in openSafari(url) })
            case .ads:
                AdListSheetView(ads: ads, onTapAd: { ad in tapAd(ad) })
            case .speedUp(let task):
                SpeedUpSheetView(task: task, onDone: {
                    activeSheet = nil
                    Task { await reloadList() }
                })
            case .auction(let task):
                AuctionSheetView(task: task, onDone: {
                    activeSheet = nil
                    Task { await reloadList() }
                })
            case .increment(let task):
                IncrementSheetView(task: task, onDone: {
                    activeSheet = nil
                    Task { await reloadList() }
                })
            case .timeList(let task):
                TimeListSheetView(task: task)
            case .safari(let url):
                SafariView(url: url)
            case .share(let image):
                ActivityView(items: [image])
            }
        }
        .alert(
            alertData?.title ?? "", isPresented: Binding(
                get: { alertData != nil },
                set: { if !$0 { alertData = nil } }
            ),
            presenting: alertData
        ) { data in
            if let primaryTitle = data.primaryTitle {
                Button(primaryTitle) { data.primaryAction?() }
            } else {
                Button("知道了") {}
            }
            Button("取消", role: .cancel) {}
        } message: { data in
            Text(data.message)
        }
    }

    // MARK: - 顶部：头像 + 手机号掩码 + 设置

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if userInfoFailed && appState.userInfo == nil {
                ErrorStateView(message: "用户信息加载失败（/User/getUserInfo），请检查网络后重试") {
                    Task { await initialLoad() }
                }
            }
            HStack(spacing: 12) {
                // 自定义头像：有就显示本地头像，没有沿用系统图标占位。
                // 点头像或名称进「头像与名称」编辑页。
                Button(action: { activeSheet = .profile }) {
                    Group {
                        if let headerAvatar {
                            Image(uiImage: headerAvatar)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 44, height: 44)
                                .clipShape(Circle())
                        } else {
                            Image(systemName: "person.circle.fill")
                                .resizable()
                                .frame(width: 44, height: 44)
                                .foregroundColor(.gray)
                        }
                    }
                }
                .buttonStyle(.plain)
                Button(action: { activeSheet = .profile }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayName.isEmpty ? (appState.userInfo?.maskedMobile ?? "未设置手机号") : displayName)
                            .font(.headline)
                            .foregroundColor(.primary)
                        if !displayName.isEmpty {
                            Text(appState.userInfo?.maskedMobile ?? "")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                Button(action: { activeSheet = .settings }) {
                    Image(systemName: "gearshape")
                        .font(.title3)
                        .foregroundColor(.primary)
                }
                .accessibilityLabel("设置")
            }
        }
    }

    // MARK: - 余额 + 提现 / 明细 / 充值

    private var balanceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("账户余额")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text("￥" + fmt3(appState.balance))
                    .font(.title2)
                    .fontWeight(.bold)
            }
            HStack(spacing: 12) {
                Button("提现 >") { appState.navigate(to: .withdraw(.balance)) }
                    .buttonStyle(.bordered)
                Button("明细") { appState.navigate(to: .record) }
                    .buttonStyle(.bordered)
                Button("充值") { appState.navigate(to: .recharge) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    // MARK: - 快捷入口：资金明细 / 常见问题 / 邀请赚钱 / 联系客服

    private var quickEntriesSection: some View {
        HStack(spacing: 0) {
            QuickEntryButton(title: "资金明细", systemImage: "list.clipboard") {
                appState.navigate(to: .record)
            }
            QuickEntryButton(title: "常见问题", systemImage: "questionmark.circle") {
                appState.navigate(to: .problem)
            }
            QuickEntryButton(title: "邀请赚钱", systemImage: "gift") {
                appState.navigate(to: .invite)
            }
            QuickEntryButton(title: "联系客服", systemImage: "headphones") {
                activeSheet = .service
            }
        }
    }

    // MARK: - 三数卡片：今日投放数 / 投放中 / 已完成

    private var statsSection: some View {
        Group {
            if let statsError {
                VStack(alignment: .leading, spacing: 8) {
                    Text("三数统计加载失败（/User/taskStatistics）：\(statsError)")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Button("重试") { Task { await loadStatistics() } }
                        .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(12)
            } else if let stats {
                HStack(spacing: 0) {
                    StatCell(title: "今日投放数", value: "\(stats.today)")
                    StatCell(title: "投放中", value: "\(stats.processes)")
                    StatCell(title: "已完成", value: "\(stats.finish)")
                }
                .padding(.vertical, 12)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(12)
            } else {
                LoadingStateView(message: "正在加载统计…")
            }
        }
    }

    // MARK: - 投放历史标题 + 新增投放

    private var historyHeaderSection: some View {
        HStack {
            Text("投放历史")
                .font(.headline)
            Spacer()
            Button(action: createPlacement) {
                Label("新增投放", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - 筛选区

    private var filterSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 日期范围：默认当天；昨日/今日快捷，再点一次取消筛选。
            HStack(spacing: 8) {
                QuickDateButton(title: "昨日", selected: quickDate == "昨日") {
                    toggleQuickDate("昨日")
                }
                QuickDateButton(title: "今日", selected: quickDate == "今日") {
                    toggleQuickDate("今日")
                }
                DatePicker(
                    "开始",
                    selection: Binding(
                        get: { startDate ?? Date() },
                        set: { startDate = $0; quickDate = nil }
                    ),
                    displayedComponents: .date
                )
                .labelsHidden()
                DatePicker(
                    "结束",
                    selection: Binding(
                        get: { endDate ?? Date() },
                        set: { endDate = $0; quickDate = nil }
                    ),
                    displayedComponents: .date
                )
                .labelsHidden()
            }
            // 搜索框：广告名称 / ID / 链接。
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                TextField("请输入广告名称、ID或链接进行搜索", text: $keywords)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                if !keywords.isEmpty {
                    Button(action: { keywords = "" }) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding(8)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(8)
            // 三个下拉：投放速度 / 订单状态 / 投放类型。
            HStack(spacing: 8) {
                FilterMenu(
                    title: speedLabel,
                    selection: $listOrder,
                    options: [
                        ("全部", ""),
                        ("均速", "0"),
                        ("加速", "-1"),
                    ]
                )
                if !appState.listStatus.isEmpty {
                    FilterMenu(
                        title: statusLabel,
                        selection: $selectedStatus,
                        options: [("全部", "")] + appState.listStatus.map { ($0.label, $0.value) }
                    )
                }
                if !appState.putTypes.isEmpty {
                    FilterMenu(
                        title: typeLabel,
                        selection: $selectedType,
                        options: [("全部", "")] + appState.putTypes.map { ($0.name, $0.type) }
                    )
                }
            }
            // 字典没拉到时如实提示是哪个接口、为什么，不静默藏起来。
            if dictLoadAttempted && (appState.putTypes.isEmpty || appState.listStatus.isEmpty) {
                HStack(spacing: 8) {
                    Text(dictFailureText)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("重试") {
                        Task {
                            await appState.loadDictionariesIfNeeded()
                            dictLoadAttempted = true
                        }
                    }
                    .font(.footnote)
                }
            }
        }
    }

    private var speedLabel: String {
        switch listOrder {
        case "0": return "均速"
        case "-1": return "加速"
        default: return "投放速度"
        }
    }

    private var statusLabel: String {
        appState.listStatus.first { $0.value == selectedStatus }?.label ?? "订单状态"
    }

    private var typeLabel: String {
        appState.putTypes.first { $0.type == selectedType }?.name ?? "投放类型"
    }

    private var dictFailureText: String {
        var missing: [String] = []
        if appState.putTypes.isEmpty { missing.append("/PutTask/getPutType（投放类型）") }
        if appState.listStatus.isEmpty { missing.append("/PutTask/getListStatus（订单状态）") }
        return "筛选字典加载失败：\(missing.joined(separator: "、"))，相关筛选已隐藏"
    }

    // MARK: - 投放历史列表（无限滚动，pageSize 10）

    private var listSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isLoadingList && tasks.isEmpty {
                LoadingStateView(message: "正在加载投放历史…")
            } else if let listError, tasks.isEmpty {
                ErrorStateView(message: "投放历史加载失败（/PutTask/list）：\(listError)") {
                    Task { await reloadList() }
                }
            } else if tasks.isEmpty {
                EmptyStateView(message: "暂无相关记录")
            } else {
                ForEach(tasks, id: \.id) { task in
                    TaskCardView(task: task, onAction: { handleCardAction($0, task: task) })
                        .onAppear {
                            if task.id == tasks.last?.id {
                                Task { await loadMore() }
                            }
                        }
                }
                if isLoadingMore {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if !hasMore {
                    HStack {
                        Spacer()
                        Text("没有更多了")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                }
                if let listError {
                    ErrorStateView(message: "继续加载失败（/PutTask/list）：\(listError)") {
                        Task { await loadMore() }
                    }
                }
            }
        }
    }

    // MARK: - 加载

    private func initialLoad() async {
        await appState.refreshUserInfo()
        userInfoFailed = appState.userInfo == nil
        await appState.loadDictionariesIfNeeded()
        dictLoadAttempted = true
        await loadStatistics()
        await reloadList()
        filtersReady = true
        await loadAds()
    }

    private func loadStatistics() async {
        do {
            let data = try await QuAPI.taskStatistics()
            if let dict = anyDict(data) {
                let result = TaskStatistics(dict)
                stats = result
                statsError = nil
                // 余额规则：has_pause_task 或余额 <3 时弹余额不足提示（每会话只弹一次）。
                if !didShowPauseAlert && (result.hasPauseTask || appState.isLowBalance) {
                    didShowPauseAlert = true
                    showLowBalancePausedAlert()
                }
            } else {
                statsError = "服务器返回的数据格式不对"
            }
        } catch {
            if isSessionExpired(error) { return }
            statsError = error.localizedDescription
        }
    }

    private func reloadList() async {
        page = 1
        listError = nil
        isLoadingList = true
        defer { isLoadingList = false }
        do {
            let (items, total) = try await fetchTaskPage(page: 1)
            tasks = items
            totalCount = total
            lastPageCount = items.count
        } catch {
            if isSessionExpired(error) { return }
            listError = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard !isLoadingList, !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let nextPage = page + 1
        do {
            let (items, total) = try await fetchTaskPage(page: nextPage)
            page = nextPage
            totalCount = total
            lastPageCount = items.count
            tasks.append(contentsOf: items)
        } catch {
            if isSessionExpired(error) { return }
            listError = error.localizedDescription
        }
    }

    private func fetchTaskPage(page: Int) async throws -> ([TaskItem], Int) {
        let data = try await QuAPI.putTaskList(
            page: page,
            pageSize: 10,
            startTime: startDate.map(yyyyMMdd),
            endTime: endDate.map(yyyyMMdd),
            listOrder: listOrder.isEmpty ? nil : listOrder,
            putStatus: selectedStatus.isEmpty ? nil : selectedStatus,
            keywords: keywords.isEmpty ? nil : keywords,
            type: selectedType.isEmpty ? nil : selectedType
        )
        guard let dict = anyDict(data) else { throw APIError.invalidResponse }
        let total = anyInt(dict["totalCount"]) ?? 0
        let list = anyArray(dict["list"]) ?? []
        return (list.compactMap { anyDict($0) }.map(TaskItem.init), total)
    }

    // MARK: - 广告弹窗（每天只弹一次）

    private func loadAds() async {
        // 广告弹窗是首页的东西：未登录不拉；登录失效后 initialLoad 的尾巴跑到
        // 这里也直接返回，不要在登录页上拉广告。
        guard appState.auth.isLoggedIn else { return }
        let today = todayString()
        if UserDefaults.standard.string(forKey: "AdtimeDay") == today { return }
        do {
            let data = try await QuAPI.helpAdLists()
            guard let dict = anyDict(data), let list = anyArray(dict["list"]) else { return }
            // status 为 0 的过滤掉（JS：0!=e.status 才展示）。
            let items = list.compactMap { anyDict($0) }
                .filter { anyInt($0["status"]) != 0 }
                .map(HelpAd.init)
            guard !items.isEmpty else { return }
            ads = items
            UserDefaults.standard.set(today, forKey: "AdtimeDay")
            activeSheet = .ads
        } catch {
            // 任务取消不是失败：首页消失（退出登录/登录失效切回登录页）时会取消
            // 正在跑的请求，取消了就静默结束，不要把 "cancelled" 当错误弹 toast
            // 到登录页上（用户 2026-12-04 截图）。
            if Task.isCancelled { return }
            if (error as? URLError)?.code == .cancelled { return }
            // 广告弹窗拉不到不阻塞首页；不静默吞错，在汇报里如实列出。
            if isSessionExpired(error) { return }
            appState.toast("广告加载失败（/public/helpAdLists）：\(error.localizedDescription)")
        }
    }

    private func tapAd(_ ad: HelpAd) {
        Task {
            do {
                _ = try await QuAPI.adClickLog(
                    slotId: ad.slotId,
                    adId: ad.adId,
                    userId: appState.userInfo?.userId ?? ""
                )
            } catch {
                if isSessionExpired(error) { return }
                appState.toast("广告点击记录失败（/Public/adClickLog）：\(error.localizedDescription)")
                return
            }
            guard let rawURL = ad.url ?? ad.path, !rawURL.isEmpty else {
                appState.toast("该广告暂无跳转链接")
                return
            }
            var target = rawURL
            if !target.contains("://") {
                target = QuAPI.siteBase + (target.hasPrefix("/") ? target : "/" + target)
            }
            // extra_data 是 a=b&c=d 形式，拆成 query 拼到跳转链接上。
            if let extra = ad.extraData, !extra.isEmpty,
               var components = URLComponents(string: target) {
                var items = components.queryItems ?? []
                for pair in extra.split(separator: "&") {
                    let kv = pair.split(separator: "=", maxSplits: 1)
                    if kv.count == 2 {
                        items.append(URLQueryItem(name: String(kv[0]), value: String(kv[1])))
                    }
                }
                components.queryItems = items
                if let url = components.url { target = url.absoluteString }
            }
            guard let url = URL(string: target) else {
                appState.toast("广告链接格式不对，打不开")
                return
            }
            activeSheet = nil
            try? await Task.sleep(nanoseconds: 300_000_000)
            activeSheet = .safari(url)
        }
    }

    private func openSafari(_ url: URL) {
        activeSheet = nil
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            activeSheet = .safari(url)
        }
    }

    // MARK: - 日期快捷

    private func toggleQuickDate(_ title: String) {
        if quickDate == title {
            quickDate = nil
            startDate = nil
            endDate = nil
        } else {
            quickDate = title
            if title == "昨日" {
                let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
                startDate = Calendar.current.startOfDay(for: yesterday)
                endDate = startDate
            } else {
                let today = Calendar.current.startOfDay(for: Date())
                startDate = today
                endDate = today
            }
        }
        Task { await reloadList() }
    }

    // MARK: - 余额不足提示

    private func showLowBalancePausedAlert() {
        alertData = AlertData(
            title: "余额不足啦",
            message: "小主，您的余额不足3元,广告已被系统暂停\n充值后系统将自动为您继续投放！！",
            primaryTitle: "去充值",
            primaryAction: { appState.navigate(to: .recharge) }
        )
    }

    private func showLowBalanceGateAlert() {
        alertData = AlertData(
            title: "余额不足啦",
            message: "小主，您的余额不足3元\n不能继续开启投放咯，先去充值吧",
            primaryTitle: "去充值",
            primaryAction: { appState.navigate(to: .recharge) }
        )
    }

    // MARK: - 新增投放

    private func createPlacement() {
        if appState.isLowBalance {
            showLowBalanceGateAlert()
            return
        }
        appState.navigate(to: .placementCreate)
    }

    // MARK: - 卡片操作

    private func handleCardAction(_ action: TaskAction, task: TaskItem) {
        switch action {
        case .openDetail:
            appState.navigate(to: .taskDetail(task))
        case .edit:
            appState.navigate(to: .placementEdit(task))
        case .cancel:
            alertData = AlertData(
                title: "确认要取消投放吗？",
                message: "",
                primaryTitle: "确定",
                primaryAction: { Task { await cancelTask(task) } }
            )
        case .repeatTask:
            repeatTask(task)
        case .pause:
            Task { await pauseTask(task, pauseStatus: "0") }
        case .resume:
            // JS 原逻辑：余额 <3 且 put_status==11 时继续投放被拦。
            if appState.isLowBalance && task.putStatus == 11 {
                showLowBalanceGateAlert()
                return
            }
            Task { await pauseTask(task, pauseStatus: "1") }
        case .speedUp:
            openSpeedUp(task)
        case .increment:
            activeSheet = .increment(task)
        case .auction:
            activeSheet = .auction(task)
        case .showTimes:
            activeSheet = .timeList(task)
        }
    }

    private func cancelTask(_ task: TaskItem) async {
        do {
            _ = try await QuAPI.changeTaskStatus(id: task.id, status: "0")
            appState.toast("取消成功")
            await reloadList()
        } catch {
            handleError(error)
        }
    }

    private func pauseTask(_ task: TaskItem, pauseStatus: String) async {
        do {
            _ = try await QuAPI.pauseControl(id: task.id, pauseStatus: pauseStatus)
            await reloadList()
        } catch {
            handleError(error)
        }
    }

    /// 再来一单：余额 <3 先弹余额不足；CPC（put_type!=1，SPEC §3.4：
    /// put_type 1=CPA、2=CPC，所以 put_type!=1 即 CPC）先调 checkMultiTask，
    /// multi 时弹提示，否则进再次投放页。
    private func repeatTask(_ task: TaskItem) {
        if appState.isLowBalance {
            showLowBalanceGateAlert()
            return
        }
        // SPEC §0.1 已纠正审计写反的映射（1=CPA、2=CPC），这里按 SPEC 执行。
        guard task.putTypeCode != 1 else {
            appState.navigate(to: .placementRepeat(task))
            return
        }
        Task {
            do {
                let data = try await QuAPI.checkMultiTask()
                let dict = anyDict(data) ?? [:]
                let multi = anyInt(dict["multi"]) == 1 || anyBool(dict["multi"]) == true
                if multi {
                    let count = anyInt(dict["task_count"]) ?? 0
                    alertData = AlertData(
                        title: "余额不足啦",
                        message: "您还有\(count)条广告未投放哦\n余额不足了，充值后再继续创建吧"
                    )
                    return
                }
                appState.navigate(to: .placementRepeat(task))
            } catch {
                handleError(error)
            }
        }
    }

    private func openSpeedUp(_ task: TaskItem) {
        // 没有更高价档位时直接提示，不打开空的选择页。
        guard !higherCpaOptions(for: task).isEmpty else {
            appState.toast("暂不支持加速")
            return
        }
        activeSheet = .speedUp(task)
    }

    // MARK: - 错误处理（code -2000 由全局通知统一处理，这里不重复弹）

    private func handleError(_ error: Error) {
        if isSessionExpired(error) { return }
        appState.toast(error.localizedDescription)
    }

    private func isSessionExpired(_ error: Error) -> Bool {
        if let apiError = error as? APIError, case .sessionExpired = apiError {
            return true
        }
        return false
    }
}

// MARK: - 弹窗 / 抽屉类型

private enum ActiveSheet: Identifiable {
    case settings
    case profile
    case service
    case ads
    case speedUp(TaskItem)
    case auction(TaskItem)
    case increment(TaskItem)
    case timeList(TaskItem)
    case safari(URL)
    case share(UIImage)

    var id: String {
        switch self {
        case .settings: return "settings"
        case .profile: return "profile"
        case .service: return "service"
        case .ads: return "ads"
        case .speedUp(let task): return "speedup-\(task.id)"
        case .auction(let task): return "auction-\(task.id)"
        case .increment(let task): return "increment-\(task.id)"
        case .timeList(let task): return "times-\(task.id)"
        case .safari(let url): return "safari-\(url.absoluteString)"
        case .share: return "share"
        }
    }
}

private struct AlertData: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var primaryTitle: String? = nil
    var primaryAction: (() -> Void)? = nil
}

enum TaskAction {
    case openDetail
    case edit
    case cancel
    case repeatTask
    case pause
    case resume
    case speedUp
    case increment
    case auction
    case showTimes
}

// MARK: - TaskItem 未进模型的原始字段
//
// Models.TaskItem 只建了渲染确认过的字段；put_type / type_status /
// show_speed_up / cpa_money / cpc_money / cpc_auction_num / progress /
// record_time / put_name / time_list / queue_num_notice 等只在列表原始字典里，
// 这里从 task.raw 宽松取用，缺字段就不显示对应 UI，不编默认值。
// 注意：扩展属性名刻意与模型字段名错开（putTypeCode 而非 putType 等），
// 避免与模型后续补字段重名导致构建冲突；语义以 SPEC §0.1 为准：
// put_type 1=CPA、2=CPC。

extension TaskItem {
    /// 计费类型：1=CPA、2=CPC（SPEC §0.1）。
    var putTypeCode: Int? { anyInt(raw["put_type"]) }
    var isCpaTask: Bool { putTypeCode == 1 }
    /// 类型是否在架：1==type_status；缺字段按 JS 逻辑视为不在架（对应按钮隐藏）。
    var typeStatusValue: Int? { anyInt(raw["type_status"]) }
    var isTypeOnShelf: Bool { typeStatusValue == 1 }
    var canShowSpeedUp: Bool { anyBool(raw["show_speed_up"]) == true }
    var cpaPrice: Double? { anyDouble(raw["cpa_money"]) ?? unitPrice }
    var cpcPrice: Double? { anyDouble(raw["cpc_money"]) ?? unitPrice }
    /// CPC 原价（有竞价时删除线显示用）。
    var cpcOriginalPrice: Double? { anyDouble(raw["cpc_put_money"]) }
    var auctionNum: Double { anyDouble(raw["cpc_auction_num"]) ?? 0 }
    var putTypeName: String? { typeName ?? anyString(raw["put_name"]) }
    var recordTimeText: String? { anyString(raw["record_time"]) ?? putDate }
    var hasTimeRange: Bool { anyInt(raw["is_date"]) == 1 || anyString(raw["is_date"]) == "1" }
    var totalClickValue: Int? { totalClick ?? anyInt(raw["total_click"]) }
    /// CPA 进度字段 progress（0–1）；缺失时不显示进度（不拿 today/day 凑数）。
    var rawProgress: Double? { anyDouble(raw["progress"]) }
    /// 排队阈值（优先抢量弹窗三档文案比较用）。
    var queueNotice: Double? { anyDouble(raw["queue_num_notice"]) }

    /// 本条自带的 CPA 速度档位数组（SPEC §3.1：投放速度名与加速候选项
    /// 都取本条 cpa_put_money，不取 getPutType 字典）。
    var itemCpaOptions: [PutType.CpaOption] {
        guard let arr = anyArray(raw["cpa_put_money"]) else { return [] }
        return arr.compactMap { anyDict($0) }.map {
            PutType.CpaOption(
                name: anyString($0["name"]),
                money: anyDouble($0["money"]),
                listOrder: anyString($0["list_order"])
            )
        }
    }

    /// 投放时间段列表：time_list 是 [["000000","235959"], ...]。
    var timeSegments: [[String]] {
        guard let list = anyArray(raw["time_list"]) else { return [] }
        return list.compactMap { item in
            guard let pair = anyArray(item) else { return nil }
            let strings = pair.compactMap { anyString($0) }
            return strings.count >= 2 ? Array(strings.prefix(2)) : nil
        }
    }
}

func yyyyMMdd(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
}

/// 首页数字 K 格式化（SPEC 前言）：>=1000 时 (n/1000).toFixed(1)，
// 末尾 .0 去掉加 K（1500→1.5K，2000→2K），否则原样显示。
func fmtK(_ value: Int?) -> String {
    guard let value else { return "0" }
    if value >= 1000 {
        let oneDecimal = String(format: "%.1f", Double(value) / 1000)
        if oneDecimal.hasSuffix(".0") { return "\(value / 1000)K" }
        return "\(oneDecimal)K"
    }
    return "\(value)"
}

/// JS 数字原样插值（`Number(x)` 的效果）：整数不带小数点，如 1→"1"、0.02→"0.02"。
/// 用于“需补 N 元差价”“竞价金额不能小于 N”“默认单价 N/次点击”等文案。
func plainNumber(_ value: Double?) -> String {
    guard let value else { return "0" }
    if value == value.rounded() { return String(format: "%.0f", value) }
    return String(value)
}

/// "000000" → "00:00:00"。
func formatHHMMSS(_ value: String) -> String {
    guard value.count == 6 else { return value }
    let h = value.prefix(2)
    let m = value.dropFirst(2).prefix(2)
    let s = value.dropFirst(4)
    return "\(h):\(m):\(s)"
}

func formatTimeSegment(_ pair: [String]) -> String {
    guard pair.count >= 2 else { return pair.joined(separator: " - ") }
    return "\(formatHHMMSS(pair[0])) 至 \(formatHHMMSS(pair[1]))"
}

/// 进度百分比文案（CPA 的 progress×100）：整数不留小数位，否则 2 位小数。
func fmtProgressPercent(_ fraction: Double) -> String {
    let percent = fraction * 100
    if percent == percent.rounded() { return "\(Int(percent))%" }
    return String(format: "%.2f%%", percent)
}

/// CPA 加速档位：取本条 cpa_put_money 里单价高于当前 CPA 单价、且
/// list_order 小于当前 list_order 的项（SPEC §3.4；数值可解析时才比后者）。
func higherCpaOptions(for task: TaskItem) -> [PutType.CpaOption] {
    let current = task.cpaPrice ?? 0
    let currentOrder = Int(task.listOrder ?? "")
    return task.itemCpaOptions.filter { option in
        guard let money = option.money, money > current else { return false }
        if let currentOrder, let optionOrder = Int(option.listOrder ?? "") {
            return optionOrder < currentOrder
        }
        return true
    }
}

// MARK: - 小组件

private struct QuickEntryButton: View {
    var title: String
    var systemImage: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.title2)
                    .foregroundColor(.blue)
                Text(title)
                    .font(.footnote)
                    .foregroundColor(.primary)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

private struct StatCell: View {
    var title: String
    var value: String

    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.title3)
                .fontWeight(.bold)
            Text(title)
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct QuickDateButton: View {
    var title: String
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(title, action: action)
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(selected ? Color.blue : Color(.secondarySystemBackground))
            .foregroundColor(selected ? .white : .primary)
            .cornerRadius(16)
    }
}

private struct FilterMenu: View {
    var title: String
    @Binding var selection: String
    var options: [(String, String)]

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.1) { option in
                    Text(option.0).tag(option.1)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.subheadline)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(8)
        }
    }
}

// MARK: - 投放历史卡片
//
// 按钮显示条件按 SPEC §3.4 的 put_status 与 type_status 组合表做
//（与 381 chunk 渲染逻辑逐条核对一致；put_type 1=CPA、2=CPC，SPEC §0.1）：
// - 编辑：CPA 时 put_status∈{1,2,9,10,11} 且在架；CPC 时 ∈{1,2,7,9,10,11} 且在架
// - 取消投放：CPA 时 ∈{1,2,9,11}；CPC 时 ∈{1,2,7,9,11}（不限 type_status）
// - 再来一单：put_status∈{4,6,8,10} 且在架
// - 暂停投放：仅 CPC，put_status==3 且在架；继续投放：仅 CPC，∈{7,11} 且在架
// - 加速投放：仅 CPA，put_status∈{1,2} 且 show_speed_up
// - 加量投放：仅 CPC，put_status∈{1,2,7,9} 且在架
// - 优先抢量：仅 CPC，put_status∈{1,2,3} 且在架且 cpc_auction>0
// 状态文案+颜色取 appState.statusItem(for:) 下发的字典；11 强制“余额不足3元”。
// type_status!=1 显示“(已下架)”后缀且禁用编辑/再来一单/暂停等操作。
// 统计区只在 total_click>0 时渲染；点击数字 ≥1000 按 K 格式化。

@MainActor
struct TaskCardView: View {
    @EnvironmentObject var appState: AppState
    var task: TaskItem
    var onAction: (TaskAction) -> Void

    private var status: Int? { task.putStatus }
    private var onShelf: Bool { task.isTypeOnShelf }

    private var canEdit: Bool {
        guard let status, onShelf else { return false }
        if task.isCpaTask { return [1, 2, 9, 10, 11].contains(status) }
        return [1, 2, 7, 9, 10, 11].contains(status)
    }

    private var canCancel: Bool {
        guard let status else { return false }
        if task.isCpaTask { return [1, 2, 9, 11].contains(status) }
        return [1, 2, 7, 9, 11].contains(status)
    }

    private var canRepeat: Bool {
        guard let status, onShelf else { return false }
        return [4, 6, 8, 10].contains(status)
    }

    private var canPause: Bool {
        !task.isCpaTask && status == 3 && onShelf
    }

    private var canResume: Bool {
        guard let status, onShelf else { return false }
        return !task.isCpaTask && [7, 11].contains(status)
    }

    private var canSpeedUp: Bool {
        task.isCpaTask && (status == 1 || status == 2) && task.canShowSpeedUp
    }

    private var canIncrement: Bool {
        guard let status, onShelf else { return false }
        return !task.isCpaTask && [1, 2, 7, 9].contains(status)
    }

    private var canAuction: Bool {
        guard let status, onShelf else { return false }
        return !task.isCpaTask && [1, 2, 3].contains(status) && (task.cpcAuction ?? 0) > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 广告名 + 状态。
            HStack(alignment: .top, spacing: 8) {
                Text(task.name ?? "未命名广告")
                    .font(.headline)
                    .lineLimit(2)
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    if task.auctionNum > 0, let status, ![6, 9].contains(status) {
                        Text("优先抢量中")
                            .font(.caption)
                            .foregroundColor(Color(hex: "31b750"))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(hex: "31b750").opacity(0.08))
                            .cornerRadius(4)
                    }
                    statusPill
                    if status == 11 {
                        Text("暂停中")
                            .font(.caption)
                            .foregroundColor(Color(hex: "ef4b4b"))
                    }
                }
            }
            if task.isCpaTask {
                cpaFields
            } else {
                cpcFields
            }
            statsRow
            if canEdit || canCancel || canRepeat || canPause || canResume {
                actionRow
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    // MARK: - 状态

    private var statusPill: some View {
        let item = appState.statusItem(for: status)
        let label: String
        if status == 11 {
            label = "余额不足3元"
        } else if let item {
            label = item.label
        } else if let status {
            label = "未知状态\(status)"
        } else {
            label = "未知状态"
        }
        var text = label
        // put_status 2（排队）时显示排队人数“(N 人)”；wait_count 为 "--" 或 0 时不显示。
        if status == 2, let wait = task.waitCount, wait != 0 {
            text += " (\(wait)人)"
        }
        return Text(text)
            .font(.caption)
            .foregroundColor(colorFromHex(item?.color, fallback: status == 11 ? .red : .gray))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(colorFromHex(item?.bgColor, fallback: Color(.systemGray5)))
            .cornerRadius(4)
    }

    // MARK: - CPA 字段

    private var cpaFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            infoRow("ID：", task.id)
            infoRow("投放日期：", (task.recordTimeText ?? "") + (onShelf ? "" : "(已下架)"))
            infoRow("投放类型：", (task.putTypeName ?? "") + (onShelf ? "" : "(已下架)"))
            infoRow("投放速度：", speedName)
            cpaProgressRow
            HStack {
                Text("CPA单价：")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text("￥" + fmt3(task.cpaPrice))
                    .font(.subheadline)
                Spacer()
                if canSpeedUp {
                    Button("加速投放") { onAction(.speedUp) }
                        .font(.subheadline)
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    /// 投放速度名：本条 cpa_put_money 按 list_order 匹配的 name（SPEC §3.1）。
    private var speedName: String {
        if let order = task.listOrder {
            return task.itemCpaOptions.first { $0.listOrder == order }?.name
                ?? task.speedText ?? ""
        }
        return task.speedText ?? ""
    }

    /// CPA 进度：progress 字段（0–1）；JS 只在 put_status∉{1,2,6} 时显示进度环。
    private var cpaProgressRow: some View {
        Group {
            if let status, ![1, 2, 6].contains(status), let raw = task.rawProgress {
                HStack(spacing: 8) {
                    Text("投放进度：")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    ProgressView(value: min(1, max(0, raw)))
                    Text(fmtProgressPercent(min(1, max(0, raw))))
                        .font(.subheadline)
                }
            }
        }
    }

    // MARK: - CPC 字段

    private var cpcFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            infoRow("ID：", task.id)
            infoRow("投放类型：", (task.putTypeName ?? "") + (onShelf ? "" : "(已下架)"))
            if let putTime = task.putTime {
                infoRow("投放日期：", task.endTime.map { "\(putTime) 至 \($0)" } ?? putTime)
            }
            if task.hasTimeRange {
                HStack {
                    Text("投放时间：")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Text(task.timeSegments.first.map(formatTimeSegment) ?? "无")
                        .font(.subheadline)
                    if task.timeSegments.count > 1 {
                        Button("更多") { onAction(.showTimes) }
                            .font(.subheadline)
                            .foregroundColor(.blue)
                    }
                }
            }
            HStack {
                Text("投放点击：")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text("\(task.dayLimitNum ?? task.limitNum ?? 0)")
                    .font(.subheadline)
                if canIncrement {
                    Button(action: { onAction(.increment) }) {
                        Image(systemName: "pencil")
                            .font(.caption)
                    }
                    .accessibilityLabel("加量投放")
                }
            }
            HStack {
                Text("CPC单价：")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text("￥" + fmt3(task.cpcPrice))
                    .font(.subheadline)
                if task.auctionNum > 0, let original = task.cpcOriginalPrice {
                    Text("￥" + fmt3(original))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .strikethrough()
                }
                Spacer()
                if canAuction {
                    Button("优先抢量") { onAction(.auction) }
                        .font(.subheadline)
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(hex: "22c147"))
                        .cornerRadius(6)
                }
            }
            cpcProgressRow
        }
    }

    /// CPC 进度：today_click_num>0 时显示“投放进度：N%”，N 为 today/day×100 取整。
    private var cpcProgressRow: some View {
        Group {
            if let limit = task.dayLimitNum ?? task.limitNum, limit > 0,
               let today = task.todayClickNum, today > 0 {
                HStack(spacing: 8) {
                    Text("投放进度：")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    ProgressView(value: min(1, Double(today) / Double(limit)))
                    Text("\(Int((Double(today) / Double(limit) * 100).rounded()))%")
                        .font(.subheadline)
                }
            }
        }
    }

    // MARK: - 统计区（只在 total_click>0 时渲染；点按进详情）

    private var statsRow: some View {
        Group {
            if (task.totalClickValue ?? 0) > 0 {
                Button(action: { onAction(.openDetail) }) {
                    HStack(spacing: 0) {
                        StatCell(title: "今日点击", value: fmtK(task.todayClick))
                        StatCell(title: "今日消耗", value: "￥" + fmt3(task.todayMoney))
                        StatCell(title: "累计点击", value: fmtK(task.totalClickValue))
                        StatCell(title: "累计消耗", value: "￥" + fmt3(task.totalMoney))
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 底部操作

    private var actionRow: some View {
        HStack(spacing: 8) {
            Spacer()
            if canEdit {
                Button("编辑") { onAction(.edit) }
                    .buttonStyle(.bordered)
            }
            if canCancel {
                Button("取消投放") { onAction(.cancel) }
                    .buttonStyle(.bordered)
                    .tint(.red)
            }
            if canRepeat {
                Button("再来一单") { onAction(.repeatTask) }
                    .buttonStyle(.bordered)
            }
            if canPause {
                Button("暂停投放") { onAction(.pause) }
                    .buttonStyle(.bordered)
                    .tint(.red)
            }
            if canResume {
                Button("继续投放") { onAction(.resume) }
                    .buttonStyle(.bordered)
            }
        }
        .font(.subheadline)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(label)
                .font(.subheadline)
                .foregroundColor(.secondary)
            Text(value)
                .font(.subheadline)
                .lineLimit(2)
        }
    }
}

// MARK: - 设置抽屉

@MainActor
struct SettingsSheetView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    var onOpenService: () -> Void
    var onOpenProfile: () -> Void

    @State private var confirmLogout = false

    var body: some View {
        NavigationStack {
            List {
                Button("头像与名称") {
                    dismiss()
                    onOpenProfile()
                }
                Button("提现账号") {
                    dismiss()
                    appState.navigate(to: .withdrawAccounts)
                }
                Button("联系客服") {
                    dismiss()
                    onOpenService()
                }
                Button("修改密码") {
                    dismiss()
                    appState.navigate(to: .editPassword)
                }
                Button("退出登录", role: .destructive) {
                    confirmLogout = true
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .alert("退出登录", isPresented: $confirmLogout) {
                Button("退出登录", role: .destructive) {
                    Task { await appState.logout() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("确定要退出当前账号吗？")
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - 客服弹窗

@MainActor
struct ServiceSheetView: View {
    @EnvironmentObject var appState: AppState
    var onOpenURL: (URL) -> Void

    @State private var shareImage: UIImage?
    @State private var showShare = false
    @State private var shareError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Text("联系客服")
                        .font(.headline)
                    qrImage
                    Text("长按图片保存到本地")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("添加说明")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                        Text("1.长按保存二维码或点击下方加入“QQ群”")
                        Text("2.有疑问请咨询群管理：客服晴儿")
                        Text("3.客服在线时间：工作日9：00-18：00")
                    }
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let shareError {
                        Text(shareError)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                    if let qqService = appState.userInfo?.qqService,
                       !qqService.isEmpty,
                       let url = absoluteURL(qqService) {
                        Button("加入QQ群") { onOpenURL(url) }
                            .buttonStyle(.borderedProminent)
                    }
                    Button("分享二维码") { Task { await prepareShare() } }
                        .buttonStyle(.bordered)
                }
                .padding(20)
            }
        }
        .presentationDetents([.medium, .large])
        .sheet(isPresented: $showShare) {
            if let shareImage {
                ActivityView(items: [shareImage])
            }
        }
    }

    private var qrImage: some View {
        Group {
            if let qr = appState.userInfo?.serviceQR,
               !qr.isEmpty,
               let url = absoluteURL(qr) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(width: 200, height: 200)
                            .onLongPressGesture { Task { await prepareShare() } }
                    case .failure:
                        Text("二维码加载失败，请稍后重试")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .frame(width: 200, height: 200)
                    case .empty:
                        ProgressView()
                            .frame(width: 200, height: 200)
                    @unknown default:
                        ProgressView()
                            .frame(width: 200, height: 200)
                    }
                }
            } else {
                Text("暂无客服二维码")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .frame(width: 200, height: 200)
            }
        }
    }

    /// 长按分享走系统分享页（存储图像/存储到文件由系统进程执行），
    /// App 本身不申请相册权限。
    private func prepareShare() async {
        shareError = nil
        guard let qr = appState.userInfo?.serviceQR,
              !qr.isEmpty,
              let url = absoluteURL(qr) else {
            shareError = "暂无客服二维码，无法分享"
            return
        }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let image = UIImage(data: data) else {
                shareError = "二维码图片加载失败，无法分享"
                return
            }
            shareImage = image
            showShare = true
        } catch {
            shareError = "二维码图片加载失败，无法分享：\(error.localizedDescription)"
        }
    }
}

// MARK: - 广告弹窗（3 秒自动轮播，SPEC §3.5/§9.1：van-swipe autoplay:3000）

@MainActor
struct AdListSheetView: View {
    var ads: [HelpAd]
    var onTapAd: (HelpAd) -> Void

    @State private var currentIndex = 0

    var body: some View {
        NavigationStack {
            TabView(selection: $currentIndex) {
                ForEach(ads.indices, id: \.self) { index in
                    let ad = ads[index]
                    Button(action: { onTapAd(ad) }) {
                        Group {
                            if let imageURL = ad.imageURL, let url = absoluteURL(imageURL) {
                                AsyncImage(url: url) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image.resizable().scaledToFit()
                                    case .failure:
                                        Text("广告图片加载失败，点击仍可打开")
                                            .font(.footnote)
                                            .foregroundColor(.secondary)
                                            .padding()
                                    case .empty:
                                        ProgressView().padding()
                                    @unknown default:
                                        ProgressView().padding()
                                    }
                                }
                            } else {
                                Text("广告，点击打开")
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                                    .padding()
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(8)
                    }
                    .buttonStyle(.plain)
                    .padding(16)
                    .tag(index)
                }
            }
            .tabViewStyle(.page)
            .navigationTitle("推荐")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                guard ads.count > 1 else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    guard !Task.isCancelled else { return }
                    currentIndex = (currentIndex + 1) % ads.count
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 加速投放：选更高价档位 → 确认补差价 → speedUp

@MainActor
struct SpeedUpSheetView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    var task: TaskItem
    var onDone: () -> Void

    @State private var confirmOption: PutType.CpaOption?
    @State private var confirmError: String?

    private var options: [PutType.CpaOption] {
        higherCpaOptions(for: task)
    }

    var body: some View {
        NavigationStack {
            List {
                if options.isEmpty {
                    Text("暂不支持加速：没有比当前更高的档位。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(options, id: \.self) { option in
                        Button(action: { confirmOption = option }) {
                            HStack {
                                Text(option.name ?? "加速档位")
                                Spacer()
                                Text("￥" + fmt3(option.money))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
                if let confirmError {
                    Text(confirmError)
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }
            .navigationTitle("加速投放")
            .navigationBarTitleDisplayMode(.inline)
            .alert(
                "提示",
                isPresented: Binding(
                    get: { confirmOption != nil },
                    set: { if !$0 { confirmOption = nil } }
                ),
                presenting: confirmOption
            ) { option in
                Button("确定") { Task { await doSpeedUp(option) } }
                Button("取消", role: .cancel) {}
            } message: { option in
                let diff = (option.money ?? 0) - (task.cpaPrice ?? 0)
                Text("需补\(plainNumber(diff))元差价，是否切换\(option.name ?? "")投放？")
            }
        }
        .presentationDetents([.medium])
    }

    private func doSpeedUp(_ option: PutType.CpaOption) async {
        guard let listOrder = option.listOrder else {
            confirmError = "该档位缺少 list_order，无法加速（/PutTask/speedUp）"
            return
        }
        do {
            _ = try await QuAPI.speedUp(id: task.id, listOrder: listOrder)
            appState.toast("加速成功")
            onDone()
        } catch {
            if let apiError = error as? APIError, case .sessionExpired = apiError { return }
            confirmError = error.localizedDescription
        }
    }
}

// MARK: - 优先抢量：校验金额 → auction；可先查排队

@MainActor
struct AuctionSheetView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    var task: TaskItem
    var onDone: () -> Void

    @State private var amountText = ""
    @State private var waitCount: Int?
    @State private var waitError: String?
    @State private var isQueryingWait = false
    @State private var submitError: String?

    /// 当前竞价值（JS 用 Ll.value.cpc_auction）；缺字段时退回 CPC 单价。
    private var currentAuction: Double { task.cpcAuction ?? task.cpcPrice ?? 0 }

    /// 当前竞价的小数位数（JS：cpc_auction.toString() 的小数位，整数时为 4）。
    private var decimalPlaces: Int {
        guard task.cpcAuction != nil else { return 4 }
        let text = String(currentAuction)
        guard let dot = text.firstIndex(of: ".") else { return 4 }
        var fraction = String(text[text.index(after: dot)...])
        while fraction.hasSuffix("0") { fraction.removeLast() }
        return fraction.isEmpty ? 4 : fraction.count
    }

    /// 排队三档文案（SPEC §9.4）：wait==0 / wait-queue_num_notice<=0 / >0。
    private var waitText: String? {
        guard let wait = waitCount else { return nil }
        if wait == 0 { return "前方暂无排队,可马上投放" }
        let notice = task.queueNotice ?? appState.putType(for: task.type)?.queueNumNotice ?? 0
        if Double(wait) - notice <= 0 {
            return "前方等待 \(wait) 条链接,等待时间较短 "
        }
        return " 前方还有 \(wait) 条链接，等待时间长，加价可加快投放 "
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("默认单价\(plainNumber(task.cpcPrice))/次点击,高于\(plainNumber(task.cpcPrice))可优先拿量")
                        .font(.footnote)
                    TextField("竞价金额", text: $amountText)
                        .keyboardType(.decimalPad)
                    HStack {
                        Button("查询排队量") {
                            // JS：空输入时弹「请输入」。
                            if amountText.isEmpty {
                                appState.toast("请输入")
                            } else {
                                Task { await queryWaitRank(actionMoney: amountText) }
                            }
                        }
                            .disabled(isQueryingWait)
                        Spacer()
                        if isQueryingWait {
                            ProgressView()
                        } else if let waitText {
                            Text(waitText)
                                .font(.footnote)
                        } else if let waitError {
                            Text(waitError)
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                if let submitError {
                    Section {
                        Text(submitError)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }
                Section {
                    Button("确定抢量") { Task { await submit() } }
                        .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("优先抢量")
            .navigationBarTitleDisplayMode(.inline)
            // 打开弹窗即按默认单价查一次排队（JS $a：action_money=e.cpc_money）。
            .task { await queryWaitRank(actionMoney: plainNumber(task.cpcPrice)) }
        }
        .presentationDetents([.medium])
    }

    private func queryWaitRank(actionMoney: String) async {
        waitError = nil
        isQueryingWait = true
        defer { isQueryingWait = false }
        do {
            let data = try await QuAPI.getWaitRank(
                id: task.id,
                type: task.type ?? "",
                actionMoney: actionMoney,
                putTime: task.putTime ?? ""
            )
            if let dict = anyDict(data) {
                waitCount = anyInt(dict["wait"])
            }
        } catch {
            if let apiError = error as? APIError, case .sessionExpired = apiError { return }
            // 排队查不到不拦抢量，如实标出是哪个接口。
            waitError = "排队信息加载失败（/PutTask/getWaitRank），可直接输入金额抢量"
        }
    }

    private func submit() async {
        submitError = nil
        guard let amount = Double(amountText) else {
            submitError = "请输入竞价金额"
            return
        }
        // JS 校验原样：<=0 拦；小于当前竞价值拦；小数位超限拦。
        if amount <= 0 {
            submitError = "竞价金额不能小于等于0"
            return
        }
        if amount < currentAuction {
            submitError = "竞价金额不能小于\(plainNumber(currentAuction))"
            return
        }
        if let fraction = amountText.split(separator: ".").last,
           amountText.contains("."), fraction.count > decimalPlaces {
            submitError = "小数点后最多只能输入\(decimalPlaces)位"
            return
        }
        do {
            _ = try await QuAPI.auction(id: task.id, actionMoney: amountText)
            appState.toast("抢量成功")
            onDone()
        } catch {
            if let apiError = error as? APIError, case .sessionExpired = apiError { return }
            submitError = error.localizedDescription
        }
    }
}

// MARK: - 加量投放：新数量下限为原值 +1

@MainActor
struct IncrementSheetView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    var task: TaskItem
    var onDone: () -> Void

    @State private var amountText = ""
    @State private var submitError: String?

    private var original: Int { task.dayLimitNum ?? task.limitNum ?? 0 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("原投放数量 \(original) 次/天，最小不低于 \(original + 1) 次/天")
                        .font(.footnote)
                    TextField("新数量（次/天）", text: $amountText)
                        .keyboardType(.numberPad)
                }
                if let submitError {
                    Section {
                        Text(submitError)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }
                Section {
                    Button("确定") { Task { await submit() } }
                        .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("加量投放")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { amountText = "\(original + 1)" }
        }
        .presentationDetents([.medium])
    }

    private func submit() async {
        submitError = nil
        guard let value = Int(amountText), value > original else {
            submitError = "加量后数量须大于原投放数量（\(original)）"
            return
        }
        do {
            _ = try await QuAPI.incrementLimit(id: task.id, limitNum: "\(value)")
            appState.toast("修改成功")
            onDone()
        } catch {
            if let apiError = error as? APIError, case .sessionExpired = apiError { return }
            submitError = error.localizedDescription
        }
    }
}

// MARK: - 投放时间段列表

struct TimeListSheetView: View {
    var task: TaskItem

    var body: some View {
        NavigationStack {
            List(task.timeSegments, id: \.self) { segment in
                Text(formatTimeSegment(segment))
            }
            .navigationTitle("投放时间")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}

// MARK: - 链接处理

/// 相对链接补本站域名；无 scheme 的一律按站内链接处理。
func absoluteURL(_ string: String) -> URL? {
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if trimmed.contains("://") { return URL(string: trimmed) }
    return URL(string: QuAPI.siteBase + (trimmed.hasPrefix("/") ? trimmed : "/" + trimmed))
}
