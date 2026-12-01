import SwiftUI
import Foundation

// MARK: - 信息类页面
//
// 接口（GAP_AUDIT.md 第 2 节；逐页依据见 site/chunks）：
// - 常见问题列表：GET /Public/getList（chunk 143：data.list[{id, title, content}]，无搜索框）
// - 问题详情：无接口，读列表页传过来的整条 ProblemItem（chunk 280）
// - 投放详情：GET /PutTask/getLinkConsume?page&pageSize=20&id（chunk 988：{totalCount, list:[{day_time, money, click_num}]}）
// - 统计总览：GET /Agent/TopData?keyword&start&end（chunk 75）
// - 统计列表：GET /Agent/list?keyword&start&end&type&page&page_size（chunk 75；type 切 tab 时 "consume" 改写成 "load"）
// - 统计明细弹窗：GET /Agent/listInfo?keyword&start&end&link_id（chunk 75；data 直接是数组）
// - 下载报表：GET /Agent/download?keyword&start&end&type（chunk 75：站方 window.open，不带 token 头；
//   文件格式与鉴权未确认，见 GAP_AUDIT.md 5.6——下载失败时 toast 如实提示，不静默吞掉）
// - 退出登录：GET /Login/logout（chunk 985；AppState.logout() 已封装，含清登录态）
// - 修改密码：只负责跳 .editPassword，提交逻辑在 EditPasswordView（另一路负责）。
//
// 验收红线：每页都是真实调用 + 真实界面，不留空页，不编假数据；
// 字段未确认、接口调不通时，界面上用友好提示如实标出（见各页的 error/empty 处理），不藏起来。

// MARK: - 私有小工具

private let quDayFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.locale = Locale(identifier: "en_US_POSIX")
    return formatter
}()

private func quDayString(_ date: Date?) -> String {
    guard let date else { return "" }
    return quDayFormatter.string(from: date)
}

/// code -2000 由 QuAPI 发 .quSessionExpired 通知、AppState 统一清登录态并 toast，
/// 调用方不要再 toast 一遍，也不要自己跳登录。
private func quIsSessionExpired(_ error: Error) -> Bool {
    guard let apiError = error as? APIError else { return false }
    if case .sessionExpired = apiError { return true }
    return false
}

/// “consume” 切 tab 时站方改写成 "load"（chunk 75 的 $ 函数；下载报表用的也是改写后的 type）。
private func quNormalizedListType(_ type: String) -> String {
    type == "consume" ? "load" : type
}

/// ratio_* 宽松解析：值可能是带正负号的字符串或数字（anyString 已统一成字符串），
/// 可能带 "%" 也可能不带；解析不出或字段缺失时返回 nil，调用方不显示箭头。
private func quRatioParts(_ ratio: String?) -> (display: String, value: Double)? {
    guard let raw = ratio?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    let stripped = raw.hasSuffix("%") ? String(raw.dropLast()) : raw
    guard let value = Double(stripped.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
    return (stripped + "%", value)
}

/// 从 Content-Disposition 头里取文件名；取不到返回 nil，调用方用默认名，不编格式后缀。
private func quFilename(fromContentDisposition header: String?) -> String? {
    guard let header, !header.isEmpty else { return nil }
    // filename*=UTF-8''xxx.xlsx
    if let range = header.range(of: "filename*=") {
        var rest = String(header[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        if let quoteRange = rest.range(of: "''") { rest = String(rest[quoteRange.upperBound...]) }
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\"; "))
        let decoded = rest.removingPercentEncoding ?? rest
        let name = URL(fileURLWithPath: decoded).lastPathComponent
        if !name.isEmpty { return name }
    }
    // filename="xxx.xlsx" / filename=xxx.xlsx
    if let range = header.range(of: "filename=") {
        var rest = String(header[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        if let semicolon = rest.firstIndex(of: ";") { rest = String(rest[..<semicolon]) }
        let name = URL(fileURLWithPath: rest.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))).lastPathComponent
        if !name.isEmpty { return name }
    }
    return nil
}

/// 按文件头猜扩展名（只用于落盘分享；格式以服务端实际下发为准，未确认——见汇报）：
/// PK 开头是 zip 系（含 xlsx），%PDF 是 PDF；都不是则不加后缀，不编格式。
private func quDownloadFilename(header: String?, data: Data) -> String {
    if let name = quFilename(fromContentDisposition: header), !name.isEmpty { return name }
    if data.starts(with: [0x50, 0x4B] as [UInt8]) { return "趣好推报表.xlsx" }
    if data.starts(with: [0x25, 0x50, 0x44, 0x46] as [UInt8]) { return "趣好推报表.pdf" }
    return "趣好推报表"
}

// MARK: - 常见问题列表
//
// GET /Public/getList：取全部问题列表（标题行，无搜索框——真机核对第 5 条确认常见问题页没有搜索框）。
// 点一条把整条 ProblemItem 传给详情页（详情页无接口，不再调一次）。

struct ProblemListView: View {
    @EnvironmentObject var appState: AppState

    @State private var items: [ProblemItem] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading && items.isEmpty {
                LoadingStateView(message: "加载中…")
            } else if let errorMessage, items.isEmpty {
                ErrorStateView(message: errorMessage) {
                    Task { await load() }
                }
            } else if items.isEmpty {
                EmptyStateView(message: "暂无相关记录")
            } else {
                List(items) { item in
                    Button {
                        appState.navigate(to: .problemDetail(item))
                    } label: {
                        HStack {
                            Text(item.title.isEmpty ? "（无标题）" : item.title)
                                .font(.body)
                                .foregroundColor(.primary)
                                .multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("常见问题")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let data = try await QuAPI.problemList()
            // 站方返回 {list:[...]}（chunk 143：t.data.list）；裸数组也兼容。
            let rawList: [Any]
            if let dict = anyDict(data), let list = anyArray(dict["list"]) {
                rawList = list
            } else if let list = anyArray(data) {
                rawList = list
            } else {
                rawList = []
            }
            items = rawList.compactMap { anyDict($0) }.map(ProblemItem.init)
        } catch {
            if quIsSessionExpired(error) { return }
            let message = "加载常见问题失败：\(error.localizedDescription)"
            errorMessage = message
            appState.toast(message)
        }
    }
}

// MARK: - 问题详情
//
// 无接口：显示列表页传过来的 ProblemItem 的标题 + HTML 正文。
// 正文是服务端下发的 HTML（含定宽图片/表格），HTMLText 渲染；解析失败显示去标签纯文本，绝不空白。
// 注意（未验证，需真机看）：HTMLText 用 AttributedString 解析 HTML，
// 正文里的远程图片能否正常加载尚未在真机上验证——若图片不显示，先看正文文字是否完整，
// 再决定是否换渲染方式；这里不用网页容器、不编占位内容。

struct ProblemDetailView: View {
    @EnvironmentObject var appState: AppState

    var problem: ProblemItem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(problem.title.isEmpty ? "（无标题）" : problem.title)
                    .font(.title3)
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if problem.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    EmptyStateView(message: "该问题暂无内容（服务端未下发正文）")
                } else {
                    HTMLText(html: problem.content)
                }
            }
            .padding()
        }
        .navigationTitle("常见问题")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 投放详情（广告消耗详情）
//
// GET /PutTask/getLinkConsume：顶部广告名称 + ID；按日列表：时间（day_time）、金额 ￥、落地量（click_num）。
// 无限滚动，pageSize 20。真机核对第 9 条：详情页累计详情实测为空——空态必须做好，
// 显示 EmptyStateView（“暂无相关记录”），不要空白或崩溃。

struct TaskDetailView: View {
    @EnvironmentObject var appState: AppState

    var task: TaskItem

    @State private var items: [LinkConsumeItem] = []
    @State private var page = 1
    @State private var totalCount = 0
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?

    private var hasMore: Bool {
        // totalCount 未下发时：本页不满 20 条即视为到底。
        if totalCount > 0 { return items.count < totalCount }
        return !items.isEmpty && items.count % 20 == 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("广告名称：\(task.name ?? "（未命名）")")
                    .font(.headline)
                Text("ID：\(task.id)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            .padding()

            Text("累计详情")
                .font(.headline)
                .padding(.horizontal)
                .padding(.bottom, 8)

            Group {
                if isLoading && items.isEmpty {
                    LoadingStateView(message: "加载中…")
                } else if let errorMessage, items.isEmpty {
                    ErrorStateView(message: errorMessage) {
                        Task { await loadFirstPage() }
                    }
                } else if items.isEmpty {
                    EmptyStateView(message: "暂无相关记录")
                } else {
                    List {
                        // LinkConsumeItem 的 id 在 day_time 为空时会每次生成新 UUID，
                        // 用下标遍历，避免列表身份抖动。
                        ForEach(items.indices, id: \.self) { index in
                            let item = items[index]
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("时间：\(item.dayTime ?? "—")")
                                        .font(.subheadline)
                                    Spacer()
                                    Text("￥\(fmt3(item.money))")
                                        .font(.subheadline)
                                        .fontWeight(.semibold)
                                        .foregroundColor(Color(hex: "22c147"))
                                }
                                Text("落地量：\(fmtInt(item.clickNum))")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 4)
                            .onAppear {
                                if index == items.count - 1 { Task { await loadMore() } }
                            }
                        }
                        if isLoadingMore {
                            HStack {
                                Spacer()
                                ProgressView()
                                Spacer()
                            }
                            .listRowSeparator(.hidden)
                        } else if !hasMore {
                            Text("没有更多了~")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .listRowSeparator(.hidden)
                        }
                    }
                    .listStyle(.plain)
                }
            }
        }
        .navigationTitle("详情")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadFirstPage() }
    }

    private func loadFirstPage() async {
        page = 1
        totalCount = 0
        await load(page: 1, replacing: true)
    }

    private func loadMore() async {
        guard !isLoading && !isLoadingMore, hasMore else { return }
        await load(page: page + 1, replacing: false)
    }

    private func load(page targetPage: Int, replacing: Bool) async {
        if replacing {
            guard !isLoading else { return }
            isLoading = true
        } else {
            guard !isLoadingMore else { return }
            isLoadingMore = true
        }
        if replacing { errorMessage = nil }
        defer {
            isLoading = false
            isLoadingMore = false
        }
        do {
            let data = try await QuAPI.getLinkConsume(page: targetPage, pageSize: 20, id: task.id)
            let rawList: [Any]
            var total: Int?
            if let dict = anyDict(data) {
                rawList = anyArray(dict["list"]) ?? []
                total = anyInt(dict["totalCount"])
            } else if let list = anyArray(data) {
                rawList = list
                total = nil
            } else {
                rawList = []
                total = nil
            }
            let newItems = rawList.compactMap { anyDict($0) }.map(LinkConsumeItem.init)
            if replacing {
                items = newItems
                totalCount = total ?? newItems.count
            } else {
                items.append(contentsOf: newItems)
                if let total { totalCount = total }
            }
            page = targetPage
        } catch {
            if quIsSessionExpired(error) { return }
            let message = "加载累计详情失败：\(error.localizedDescription)"
            appState.toast(message)
            if replacing {
                errorMessage = message
            }
            // 翻页失败只 toast，不清空已加载的列表。
        }
    }
}

// MARK: - 统计（数据总览，代理账号落地页）
//
// PC 端页面重排成移动端（GAP_AUDIT.md 3.18 / chunk 75、985）：
// 不照搬 Element Plus 大表格 + 200px 左侧菜单；顶部栏放修改密码、退出；
// 筛选：广告名称关键词 + 开始/结束日期；
// 顶部 6 数（GET /Agent/TopData）：创建广告数、等待投放、投放中、已完成、累计落地量、累计消耗金额，
// 各带“较上周期”涨跌箭头（ratio_* 字段，值可能是带正负号的字符串或数字，宽松显示；
// 没有 ratio 字段时不显示箭头；等待投放 / 投放中两项站方本来就没有 ratio 字段）；
// 6 张卡同时是类型筛选 tab：全部 ""、等待投放 "wait"、投放中 "put"、已完成 "complete"、
// 累计落地量 "load"、累计消耗金额 "load"（站方就是这么写的）；
// 表格重排成移动端卡片列表（GET /Agent/list，pageSize 10）；
// 明细弹窗（GET /Agent/listInfo，link_id 为广告 id）：扣费时间、落地量、消耗金额；
// 下载报表（GET /Agent/download）：写临时文件后用 ActivityView 分享/存到文件 App。
//
// 未确认、如实标出（不编、不藏）：
// 1. TopData 除了 6 数还会下发 balance（账户余额，chunk 75 第 7 张卡），
//    但 AgentTopData 模型里没有这个字段、初始值里也没有——本页从原始字典里另取，
//    有字段才显示第 7 张卡，没有就不显示，不编 0。
// 2. /Agent/download 的鉴权与文件格式未确认（GAP_AUDIT.md 5.6）：
//    站方用 window.open 直接打开、不带 token 头，本页的 agentDownload 同样不带 token 头；
//    若服务端实际要求登录态/返回的不是文件，下载失败会在界面 toast 里写明原因。

struct StatisticsView: View {
    @EnvironmentObject var appState: AppState

    // 筛选
    @State private var keyword = ""
    @State private var startDate: Date?
    @State private var endDate: Date?

    // 顶部 6 数
    @State private var topData: AgentTopData?
    @State private var topBalance: Double?
    @State private var topLoading = false
    @State private var topError: String?

    // 列表
    @State private var rows: [AgentRow] = []
    @State private var listPage = 1
    @State private var totalCount = 0
    @State private var listLoading = false
    @State private var listLoadingMore = false
    @State private var listError: String?
    @State private var listGeneration = 0

    // 类型 tab：1 全部 ""、2 wait、3 put、4 complete、5 load（落地量）、6 load（消耗金额）
    @State private var selectedType = ""
    @State private var selectedTab = 1

    // 明细弹窗
    @State private var detailRow: AgentRow?

    // 下载报表
    @State private var isDownloading = false
    @State private var shareURL: URL?
    @State private var showShare = false

    @State private var showLogoutConfirm = false

    private var startString: String { quDayString(startDate) }
    private var endString: String { quDayString(endDate) }

    private var hasMore: Bool {
        if totalCount > 0 { return rows.count < totalCount }
        return !rows.isEmpty && rows.count % 10 == 0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                filterSection

                if let topError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundColor(.orange)
                        Text(topError)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("重试") { Task { await loadTop() } }
                            .font(.footnote)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.12))
                    .cornerRadius(8)
                }

                topCardsSection

                listSection
            }
            .padding()
        }
        .navigationTitle("数据总览")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 16) {
                    Button("修改密码") {
                        appState.navigate(to: .editPassword)
                    }
                    Button("退出") {
                        showLogoutConfirm = true
                    }
                }
            }
        }
        .alert("退出登录", isPresented: $showLogoutConfirm) {
            Button("取消", role: .cancel) {}
            Button("退出登录", role: .destructive) {
                Task { await appState.logout() }
            }
        } message: {
            Text("退出后需要重新登录。")
        }
        .sheet(item: $detailRow) { row in
            AgentDetailSheetView(
                row: row,
                keyword: keyword,
                start: startString,
                end: endString
            )
        }
        .sheet(isPresented: $showShare) {
            if let shareURL {
                ActivityView(items: [shareURL])
            }
        }
        .task { await reloadAll() }
        .onChange(of: startDate) { _ in Task { await reloadAll() } }
        .onChange(of: endDate) { _ in Task { await reloadAll() } }
    }

    // MARK: - 筛选区

    private var filterSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("请输入广告名称", text: $keyword)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.search)
                    .onSubmit { Task { await reloadAll() } }
                Button {
                    Task { await reloadAll() }
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.bordered)
            }

            HStack(spacing: 8) {
                datePickerRow(label: "开始日期", date: $startDate)
                datePickerRow(label: "结束日期", date: $endDate)
            }

            HStack(spacing: 8) {
                Button("查询") { Task { await reloadAll() } }
                    .buttonStyle(.borderedProminent)
                Button {
                    Task { await downloadReport() }
                } label: {
                    if isDownloading {
                        ProgressView()
                    } else {
                        Text("下载报表")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isDownloading)
            }
        }
    }

    private func datePickerRow(label: String, date: Binding<Date?>) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.footnote)
                .foregroundColor(.secondary)
            DatePicker(
                "",
                selection: Binding(
                    get: { date.wrappedValue ?? Date() },
                    set: { date.wrappedValue = $0 }
                ),
                displayedComponents: .date
            )
            .labelsHidden()
            .datePickerStyle(.compact)
            if date.wrappedValue != nil {
                Button("清除") { date.wrappedValue = nil }
                    .font(.footnote)
            }
        }
    }

    // MARK: - 顶部 6 数（同时是类型 tab）

    private var topCardsSection: some View {
        Group {
            if topLoading && topData == nil {
                LoadingStateView(message: "加载数据总览中…")
            } else if topData == nil {
                // 总览没拿到就不渲染数字卡：显示 0 会是假数据。
                // 失败原因已在上方的 topError 横条里写明并带重试。
                EmptyStateView(message: "数据总览暂未加载")
            } else {
                LazyVGrid(
                    columns: [GridItem(.flexible()), GridItem(.flexible())],
                    spacing: 12
                ) {
                    statCard(
                        title: "创建广告数",
                        value: fmtInt(topData?.createCount),
                        ratio: topData?.ratioCreateCount,
                        type: "", tab: 1
                    )
                    statCard(
                        title: "等待投放",
                        value: fmtInt(topData?.waitCount),
                        ratio: nil,
                        type: "wait", tab: 2
                    )
                    statCard(
                        title: "投放中",
                        value: fmtInt(topData?.putCount),
                        ratio: nil,
                        type: "put", tab: 3
                    )
                    statCard(
                        title: "已完成",
                        value: fmtInt(topData?.completeCount),
                        ratio: topData?.ratioCompleteCount,
                        type: "complete", tab: 4
                    )
                    statCard(
                        title: "累计落地量",
                        value: fmtInt(topData?.clickCount),
                        ratio: topData?.ratioClickCount,
                        type: "load", tab: 5
                    )
                    statCard(
                        title: "累计消耗金额",
                        value: "￥\(fmt3(topData?.flowConsume))",
                        ratio: topData?.ratioFlowConsume,
                        type: "load", tab: 6
                    )
                    // 第 7 张卡“账户余额”：站方 TopData 会下发 balance（chunk 75），
                    // 但模型里没这个字段——原始字典里有才显示，没有就不显示，不编 0；
                    // 它不是筛选 tab，不可点。
                    if let topBalance {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("账户余额")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            Text("￥\(fmt3(topBalance))")
                                .font(.title3)
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(10)
                    }
                }
            }
        }
    }

    private func statCard(title: String, value: String, ratio: String?, type: String, tab: Int) -> some View {
        let isSelected = selectedTab == tab
        return Button {
            selectTab(type: type, tab: tab)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text(value)
                    .font(.title3)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                ratioLabel(ratio)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? Color.green : Color.clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
    }

    /// 较上周期：站方 ratio>0 显示红色上升箭头、ratio<0 显示绿色下降箭头；
    /// 没有 ratio 字段或解析不出时不显示这一行，不编数据。
    @ViewBuilder
    private func ratioLabel(_ ratio: String?) -> some View {
        if let parts = quRatioParts(ratio) {
            HStack(spacing: 4) {
                Text("较上周期 \(parts.display)")
                    .font(.footnote)
                    .foregroundColor(parts.value > 0 ? Color(hex: "f53f3f") : Color(hex: "22c147"))
                if parts.value > 0 {
                    Text("▲")
                        .font(.footnote)
                        .foregroundColor(Color(hex: "f53f3f"))
                } else if parts.value < 0 {
                    Text("▼")
                        .font(.footnote)
                        .foregroundColor(Color(hex: "22c147"))
                }
            }
        }
    }

    // MARK: - 卡片列表（原 PC 表格重排）

    private var listSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("广告列表")
                    .font(.headline)
                Spacer()
                if totalCount > 0 {
                    Text("共 \(totalCount) 条")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }

            if listLoading && rows.isEmpty {
                LoadingStateView(message: "加载中…")
            } else if let listError, rows.isEmpty {
                ErrorStateView(message: listError) {
                    Task { await loadList(page: 1, replacing: true) }
                }
            } else if rows.isEmpty {
                EmptyStateView(message: "暂无相关记录")
            } else {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(row.name ?? "（未命名）")
                                .font(.headline)
                                .lineLimit(2)
                            Spacer()
                            if let status = row.putStatusStr, !status.isEmpty {
                                Text(status)
                                    .font(.footnote)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color.blue.opacity(0.12))
                                    .foregroundColor(.blue)
                                    .cornerRadius(6)
                            }
                        }
                        Text("ID：\(row.id)")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        if let createTime = row.createTime, !createTime.isEmpty {
                            Text("创建时间：\(createTime)")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                        HStack(spacing: 16) {
                            Text("投放数量：\(fmtInt(row.putNum))")
                            Text("落地量：\(fmtInt(row.clickFlow))")
                        }
                        .font(.subheadline)
                        HStack {
                            Text("消耗总额：￥\(fmt3(row.consumeFlow))")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Spacer()
                            Button("明细") { detailRow = row }
                                .font(.subheadline)
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(10)
                }

                if listLoadingMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .padding(.vertical, 8)
                } else if hasMore {
                    Button("加载更多") { Task { await loadMoreList() } }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                } else {
                    Text("没有更多了~")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 8)
                }
            }
        }
    }

    // MARK: - 加载

    private func selectTab(type: String, tab: Int) {
        selectedType = quNormalizedListType(type)
        selectedTab = tab
        Task { await loadList(page: 1, replacing: true) }
    }

    private func reloadAll() async {
        await loadTop()
        await loadList(page: 1, replacing: true)
    }

    private func loadTop() async {
        guard !topLoading else { return }
        topLoading = true
        topError = nil
        defer { topLoading = false }
        do {
            let data = try await QuAPI.agentTopData(keyword: keyword, start: startString, end: endString)
            guard let dict = anyDict(data) else { return }
            topData = AgentTopData(dict)
            // balance 不在 AgentTopData 模型里，原始字典里有才取，没有不显示。
            topBalance = anyDouble(dict["balance"])
        } catch {
            if quIsSessionExpired(error) { return }
            let message = "数据总览加载失败：\(error.localizedDescription)"
            topError = message
            appState.toast(message)
        }
    }

    private func loadMoreList() async {
        guard !listLoading && !listLoadingMore, hasMore else { return }
        await loadList(page: listPage + 1, replacing: false)
    }

    private func loadList(page targetPage: Int, replacing: Bool) async {
        if replacing {
            guard !listLoading else { return }
            listLoading = true
        } else {
            guard !listLoadingMore else { return }
            listLoadingMore = true
        }
        if replacing { listError = nil }
        listGeneration += 1
        let generation = listGeneration
        defer {
            listLoading = false
            listLoadingMore = false
        }
        do {
            let data = try await QuAPI.agentList(
                keyword: keyword, start: startString, end: endString,
                type: quNormalizedListType(selectedType),
                page: targetPage, pageSize: 10
            )
            guard generation == listGeneration else { return }
            let rawList: [Any]
            var total: Int?
            if let dict = anyDict(data) {
                rawList = anyArray(dict["list"]) ?? []
                total = anyInt(dict["totalCount"])
            } else if let list = anyArray(data) {
                rawList = list
                total = nil
            } else {
                rawList = []
                total = nil
            }
            let newRows = rawList.compactMap { anyDict($0) }.map(AgentRow.init)
            if replacing {
                rows = newRows
                totalCount = total ?? newRows.count
            } else {
                rows.append(contentsOf: newRows)
                if let total { totalCount = total }
            }
            listPage = targetPage
        } catch {
            if quIsSessionExpired(error) { return }
            guard generation == listGeneration else { return }
            let message = "加载广告列表失败：\(error.localizedDescription)"
            appState.toast(message)
            if replacing {
                listError = message
            }
            // 翻页失败只 toast，不清空已加载的列表。
        }
    }

    // MARK: - 下载报表

    private func downloadReport() async {
        guard !isDownloading else { return }
        isDownloading = true
        defer { isDownloading = false }
        do {
            let (data, disposition) = try await QuAPI.agentDownload(
                keyword: keyword, start: startString, end: endString,
                type: quNormalizedListType(selectedType)
            )
            guard !data.isEmpty else {
                appState.toast("下载报表失败：服务端返回的文件为空")
                return
            }
            let filename = quDownloadFilename(header: disposition, data: data)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
            try data.write(to: url, options: .atomic)
            shareURL = url
            showShare = true
        } catch {
            if quIsSessionExpired(error) { return }
            // 鉴权与文件格式未确认（GAP_AUDIT.md 5.6）：失败原因如实 toast，不静默吞掉。
            appState.toast("下载报表失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - 统计明细弹窗
//
// GET /Agent/listInfo：扣费时间（create_time）、落地量（click_num）、消耗金额（money）。
// 站方把 data 直接当数组用；字典 {list:[...]} 也兼容。失败给重试，不静默吞掉。

private struct AgentDetailSheetView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var row: AgentRow
    var keyword: String
    var start: String
    var end: String

    @State private var detailRows: [AgentDetailRow] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var hasLoaded = false

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && !hasLoaded {
                    LoadingStateView(message: "加载明细中…")
                } else if let errorMessage, detailRows.isEmpty {
                    ErrorStateView(message: errorMessage) {
                        Task { await load() }
                    }
                } else if detailRows.isEmpty {
                    EmptyStateView(message: "暂无明细记录")
                } else {
                    List {
                        // AgentDetailRow 的 id 在 create_time 为空时会每次生成新 UUID，
                        // 用下标遍历，避免列表身份抖动。
                        ForEach(detailRows.indices, id: \.self) { index in
                            let item = detailRows[index]
                            VStack(alignment: .leading, spacing: 6) {
                                Text("扣费时间：\(item.createTime ?? "—")")
                                    .font(.subheadline)
                                HStack(spacing: 16) {
                                    Text("落地量：\(fmtInt(item.clickNum))")
                                    Text("消耗金额：￥\(fmt3(item.money))")
                                }
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("明细")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("我知道了") { dismiss() }
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            let data = try await QuAPI.agentListInfo(
                keyword: keyword, start: start, end: end, linkId: row.id
            )
            let rawList: [Any]
            if let list = anyArray(data) {
                rawList = list
            } else if let dict = anyDict(data), let list = anyArray(dict["list"]) {
                rawList = list
            } else {
                rawList = []
            }
            detailRows = rawList.compactMap { anyDict($0) }.map(AgentDetailRow.init)
        } catch {
            if quIsSessionExpired(error) { return }
            let message = "加载明细失败：\(error.localizedDescription)"
            errorMessage = message
            appState.toast(message)
        }
    }
}
