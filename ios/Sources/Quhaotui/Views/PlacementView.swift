import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 新增 / 编辑 / 再次投放（chunk 233，SPEC_DETAILS.md §2）
//
// 计费映射以 SPEC §0.1 为准（审计写反了）：put_type 1=CPA、2=CPC。
// - CPA（put_type==1）区：单个投放日期 + 投放速度档位（cpa_put_money）。
// - CPC（put_type==2）区：投放日期区间 + 投放时间范围（is_date==1 时）
//   + 投放地区（type 76）+ CPC 单价 + 优先抢量 + 投放数量。
// 提交体是 18 个 listDate 字段全量（SPEC §2.1）：create 全量、edit 加 id、
// batchCreate 加 urlData。数组字段（city_code、time_list_all）按 web 实际发送的
// 数组语义以索引键（city_code[0]、time_list_all[0]…）提交——服务端语言未确认，
// 若实测不认再改（见最终汇报“未确认”项）。
// 余额、-2000 等：错误一律 appState.toast；code -2000 由全局通知统一处理，
// 这里 catch 到 sessionExpired 时不再重复 toast。

enum PlacementMode {
    case create
    case edit(TaskItem)
    case repeatTask(TaskItem)
}

// MARK: - 日期 / 时间小工具

private let placementDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.locale = Locale(identifier: "en_US_POSIX")
    return formatter
}()

private func placementDate(from string: String) -> Date? {
    placementDateFormatter.date(from: string)
}

private func placementString(from date: Date) -> String {
    placementDateFormatter.string(from: date)
}

private func placementToday() -> String {
    placementString(from: Date())
}

private func placementDay(byAdding days: Int, to date: Date) -> Date {
    Calendar.current.date(byAdding: .day, value: days, to: date) ?? date
}

/// "HH:mm:ss" → 秒数。
private func placementSeconds(_ hms: String) -> Int {
    let parts = hms.split(separator: ":").compactMap { Int($0) }
    guard parts.count == 3 else { return 0 }
    return parts[0] * 3600 + parts[1] * 60 + parts[2]
}

/// 秒数 → "HH:mm:ss"。
private func placementHMS(_ seconds: Int) -> String {
    String(format: "%02d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
}

/// "HHMMSS"（去冒号）。
private func placementCompact(_ hms: String) -> String {
    hms.replacingOccurrences(of: ":", with: "")
}

/// 金额去尾零插值（如 0.02 → "0.02"，JS 里 `${money}` 的效果）。
private func placementMoney(_ value: Double) -> String {
    String(format: "%g", value)
}

/// Double 的小数位数；整数时按 SPEC §3.4 取 4（JS 里整数 toString 无小数点）。
private func placementDecimalPlaces(_ value: Double) -> Int {
    if value == value.rounded() { return 4 }
    let text = String(value)
    guard let dot = text.firstIndex(of: ".") else { return 4 }
    return text.distance(from: text.index(after: dot), to: text.endIndex)
}

/// 输入字符串的小数位数（无小数点为 0）。
private func placementInputDecimals(_ text: String) -> Int {
    guard let dot = text.firstIndex(of: ".") else { return 0 }
    return text.distance(from: text.index(after: dot), to: text.endIndex)
}

/// 一段时间范围（站方 time_list 的一段，形如 ["000000","235959"]）。
struct TimeSegment: Identifiable, Hashable {
    var id = UUID()
    var start: String // "HH:mm:ss"
    var end: String // "HH:mm:ss"
}

struct PlacementView: View {
    @EnvironmentObject var appState: AppState
    let mode: PlacementMode

    // MARK: - 模式

    private var isEdit: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var isRepeat: Bool {
        if case .repeatTask = mode { return true }
        return false
    }

    private var sourceTask: TaskItem? {
        switch mode {
        case .edit(let task), .repeatTask(let task):
            return task
        case .create:
            return nil
        }
    }

    /// 编辑时类型已下架 → 转成再次投放（按任务要求；JS 原代码该分支会抛错，见 §0.4）。
    @State private var convertedToRepeat = false

    private var effectiveIsEdit: Bool { isEdit && !convertedToRepeat }
    private var effectiveIsRepeat: Bool { isRepeat || convertedToRepeat }

    private var pageTitle: String {
        if effectiveIsEdit { return "编辑投放" }
        if effectiveIsRepeat { return "再次投放" }
        return "新增投放"
    }

    // MARK: - 加载状态

    @State private var didSetup = false
    @State private var loadingTypes = true
    @State private var loadError: String?

    // MARK: - 表单状态（对齐 SPEC §2.1 的 18 个 listDate 字段）

    @State private var name = ""
    @State private var selectedType: PutType?
    @State private var putTime = "" // yyyy-MM-dd；CPC 时为区间开始日
    @State private var endTime = "" // CPC 区间结束日
    @State private var url = ""
    @State private var homeURL = ""
    @State private var listOrder = "0"
    @State private var limitNum = ""
    @State private var timeSegments: [TimeSegment] = []
    @State private var timeListStr = ""
    @State private var actionMoney = ""
    @State private var speedMoney = ""
    /// CPC 单价（J.value[0]）：编辑时取任务的 cpc_money，否则取类型 cpc_put_money。
    @State private var unitPrice: Double = 0
    @State private var selectedRegions: [RegionItem] = []
    @State private var allRegions: [RegionItem] = PlacementView.builtinRegions
    @State private var regionLoadError: String?
    @State private var pendingRegionCodes: [String]?

    // MARK: - 弹窗 / 派生状态

    @State private var showTypePicker = false
    @State private var showDateSheet = false
    @State private var draftStartDate = Date()
    @State private var draftEndDate = Date()
    @State private var showTimeEditor = false
    @State private var showRegionPicker = false
    @State private var showAuction = false
    @State private var showBatch = false
    @State private var submitting = false
    @State private var showLowBalance = false
    @State private var showCancelConfirm = false
    @State private var showMultiTaskAlert = false
    @State private var multiTaskCount = 0
    @State private var pendingSpeedOption: PutType.CpaOption?
    @State private var showSpeedConfirm = false
    @State private var waitCount: Int?
    @State private var waitError: String?
    @State private var titleProblemLoading = false

    static var builtinRegions: [RegionItem] {
        [
            RegionItem(["city_code": "1", "name": "全国"]),
            RegionItem(["city_code": "110000", "name": "北京市"]),
            RegionItem(["city_code": "120000", "name": "天津市"]),
            RegionItem(["city_code": "310000", "name": "上海市"]),
            RegionItem(["city_code": "500000", "name": "重庆市"]),
        ]
    }

    // MARK: - 派生值

    private var isCPA: Bool { selectedType?.billingMethod == "1" }
    private var isCPC: Bool { selectedType?.billingMethod == "2" }
    private var isDateRequired: Bool { selectedType?.isDate == "1" }
    private var isRegionType: Bool { selectedType?.type == "76" }

    /// 创建模式且 is_today_put=="1" 时日期不可改（默认当天，见 SPEC §2.3）。
    private var dateEditable: Bool {
        if effectiveIsEdit || effectiveIsRepeat { return true }
        return selectedType?.isTodayPut != "1"
    }

    /// 速度档位列表：cpa_put_money 里 money>0 的项（SPEC §2.3）。
    private var speedOptions: [PutType.CpaOption] {
        (selectedType?.cpaOptions ?? []).filter { ($0.money ?? 0) > 0 }
    }

    private var currentSpeedOption: PutType.CpaOption? {
        speedOptions.first { $0.listOrder == listOrder }
    }

    /// 投放数量快捷选项：default_deliver 逗号切分；没有时用真机看到的 150/160/180。
    private var limitShortcuts: [String] {
        let parts = (selectedType?.defaultDeliver ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? ["150", "160", "180"] : parts
    }

    /// limit_num 输入框 min 与 placeholder（cpc_put_num，缺省 50 次/天）。
    private var limitMin: Int {
        if let num = selectedType?.cpcPutNum, num > 0 { return Int(num) }
        return 50
    }

    /// 竞价下限：类型 cpc_put_money（SPEC §2.6 Te）。
    private var priceFloor: Double { selectedType?.cpcPutMoney ?? 0 }

    private var regionText: String {
        selectedRegions.map(\.name).joined(separator: ",")
    }

    private var areaTimeText: String {
        endTime.isEmpty ? "" : "\(putTime)至\(endTime)"
    }

    /// 是否显示取消投放：编辑/再次投放进入且原任务状态为 1 或 2（SPEC §2.4）。
    private var showCancelButton: Bool {
        guard isEdit || isRepeat, let status = sourceTask?.putStatus else { return false }
        return status == 1 || status == 2
    }

    /// 链接输入框是否禁用：编辑且原任务状态为 9/10/7（SPEC §2.4）。
    private var urlDisabled: Bool {
        guard isEdit || isRepeat, let status = sourceTask?.putStatus else { return false }
        return status == 9 || status == 10 || status == 7
    }

    /// 优先抢量入口：CPC、非编辑、cpc_auction>0（SPEC §2.4）。
    private var showAuctionEntry: Bool {
        isCPC && !effectiveIsEdit && (selectedType?.cpcAuction ?? 0) > 0
    }

    /// 提交按钮高亮条件（仅样式，点击仍走 Qe 校验，SPEC §2.4）。
    private var submitReady: Bool {
        guard !name.isEmpty, !putTime.isEmpty, !url.isEmpty else { return false }
        if selectedType?.type == "60", homeURL.isEmpty { return false }
        if isCPC {
            if isDateRequired, timeListStr.isEmpty { return false }
            if limitNum.isEmpty { return false }
        }
        return true
    }

    /// 日期选择器范围：今天～今天+30 天；已填的旧日期超出范围时把范围扩到它，
    /// 避免确认时被静默改掉。
    private var datePickerRange: ClosedRange<Date> {
        let today = Calendar.current.startOfDay(for: Date())
        let maxDate = placementDay(byAdding: 30, to: today)
        var lower = today
        var upper = maxDate
        if let put = placementDate(from: putTime) {
            lower = min(lower, Calendar.current.startOfDay(for: put))
            upper = max(upper, put)
        }
        if let end = placementDate(from: endTime) {
            upper = max(upper, end)
        }
        return lower...upper
    }

    // MARK: - 界面

    var body: some View {
        Group {
            if loadingTypes {
                LoadingStateView(message: "加载投放类型…")
            } else if let loadError {
                ErrorStateView(message: loadError) {
                    Task { await setup(forceReload: true) }
                }
            } else {
                form
            }
        }
        .navigationTitle(pageTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if !didSetup {
                didSetup = true
                await setup()
            }
        }
        .onChange(of: putTime) { _ in refreshWaitRankIfNeeded() }
        .sheet(isPresented: $showTypePicker) {
            typePickerSheet
        }
        .sheet(isPresented: $showDateSheet) {
            datePickerSheet
        }
        .sheet(isPresented: $showTimeEditor) {
            TimeRangeEditorSheet(
                initialSegments: timeSegments,
                onCommit: { segments in
                    timeSegments = segments
                    rebuildTimeListText()
                }
            )
        }
        .sheet(isPresented: $showRegionPicker) {
            RegionPickerSheet(
                selected: $selectedRegions,
                allRegions: allRegions,
                loadError: regionLoadError,
                onRetryLoad: { Task { await loadRegions() } }
            )
        }
        .sheet(isPresented: $showAuction) {
            AuctionSheet(
                unitPrice: unitPrice,
                priceFloor: priceFloor,
                cpcAuction: selectedType?.cpcAuction ?? 0,
                queueNumNotice: selectedType?.queueNumNotice ?? 0,
                putTime: putTime,
                type: selectedType?.type ?? "",
                taskId: sourceTask?.id ?? "",
                initialMoney: actionMoney.isEmpty ? placementMoney(unitPrice) : actionMoney,
                onConfirm: { money in
                    actionMoney = money
                    refreshWaitRankIfNeeded()
                }
            )
        }
        .sheet(isPresented: $showBatch) {
            if let type = selectedType {
                BatchCreateSheet(
                    putType: type,
                    listDate: buildListDate(),
                    speedOptions: speedOptions,
                    cpcMoney: Double(cpcMoneyForSubmit()) ?? unitPrice,
                    onSuccess: { appState.popToRoot() }
                )
            }
        }
        .alert("余额不足啦", isPresented: $showLowBalance) {
            Button("取消", role: .cancel) {}
            Button("去充值") { appState.navigate(to: .recharge) }
        } message: {
            Text("小主，您的余额不足3元，先去充值吧")
        }
        .alert("确认要取消投放吗？", isPresented: $showCancelConfirm) {
            Button("关闭", role: .cancel) {}
            Button("确定", role: .destructive) { cancelTask() }
        }
        .alert("余额不足啦", isPresented: $showMultiTaskAlert) {
            Button("取消", role: .cancel) {}
            Button("去充值") { appState.navigate(to: .recharge) }
        } message: {
            Text("您还有\(multiTaskCount)条广告未投放哦\n余额不足了，充值后再继续创建吧")
        }
        .alert("切换投放速度", isPresented: $showSpeedConfirm) {
            Button("取消", role: .cancel) { pendingSpeedOption = nil }
            Button("确认") {
                if let option = pendingSpeedOption {
                    applySpeedOption(option)
                }
                pendingSpeedOption = nil
            }
        } message: {
            if let option = pendingSpeedOption {
                let current = currentSpeedOption?.money ?? sourceTask?.unitPrice ?? 0
                let diff = (option.money ?? 0) - current
                Text("需补\(placementMoney(diff))元差价，是否切换\(option.name ?? "")投放？")
            }
        }
    }

    private var form: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("仅对自己展示", text: $name)
                        .onChange(of: name) { _ in
                            if name.count > 10 { name = String(name.prefix(10)) }
                        }
                    HStack {
                        Spacer()
                        Text("\(name.count)/10")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            } header: {
                Text("广告名")
            }

            Section {
                if effectiveIsEdit {
                    HStack {
                        Text(selectedType?.name ?? "未知类型")
                        if let mark = selectedType?.cornerMark, !mark.isEmpty {
                            Text(mark)
                                .font(.caption2)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.red)
                                .foregroundColor(.white)
                                .cornerRadius(3)
                        }
                        Spacer()
                        Text("编辑模式下类型不可切换")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } else {
                    Button {
                        showTypePicker = true
                    } label: {
                        HStack {
                            Text(selectedType?.name ?? "请选择投放类型")
                                .foregroundColor(selectedType == nil ? .secondary : .primary)
                            if let mark = selectedType?.cornerMark, !mark.isEmpty {
                                Text(mark)
                                    .font(.caption2)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.red)
                                    .foregroundColor(.white)
                                    .cornerRadius(3)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            } header: {
                Text("投放类型")
            }

            if isCPA {
                cpaSection
            }
            if isCPC {
                cpcSection
            }

            if selectedType?.type == "60" {
                Section {
                    TextField("请输入生活号主页分享链接", text: $homeURL)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                } header: {
                    Text("生活号主页分享链接")
                }
            }

            Section {
                VStack(alignment: .trailing, spacing: 4) {
                    if let title = selectedType?.title, !title.isEmpty {
                        Button(title) { openTitleProblem() }
                            .font(.caption)
                            .foregroundColor(.blue)
                            .disabled(titleProblemLoading)
                    }
                    TextField(urlPlaceholder, text: $url)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .disabled(urlDisabled)
                }
            } header: {
                Text(urlLabel)
            }

            if selectedType?.type != "108" {
                Section {
                    Button("批量创建") { openBatch() }
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }

            Section {
                HintText(text: hintText)
            }

            Section {
                Button {
                    submit()
                } label: {
                    HStack {
                        Spacer()
                        if submitting {
                            ProgressView()
                        } else {
                            Text("提交")
                        }
                        Spacer()
                    }
                }
                .disabled(submitting)
                .opacity(submitReady ? 1 : 0.6)

                if showCancelButton {
                    Button("取消投放", role: .destructive) {
                        showCancelConfirm = true
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
    }

    /// CPA 区：单个投放日期 + 投放速度档位。
    private var cpaSection: some View {
        Group {
            Section {
                Button {
                    openDateSheet()
                } label: {
                    HStack {
                        Text("投放日期")
                        Spacer()
                        Text(putTime.isEmpty ? "点击选择投放日期" : putTime)
                            .foregroundColor(putTime.isEmpty ? .secondary : .primary)
                    }
                }
                .disabled(!dateEditable)
                if !dateEditable {
                    HintText(text: "该类型仅可投当天")
                }
            } header: {
                Text("投放日期")
            }

            Section {
                if speedOptions.isEmpty {
                    Text("暂无速度档位")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 110))],
                        alignment: .leading, spacing: 8
                    ) {
                        ForEach(Array(speedOptions.enumerated()), id: \.offset) { _, option in
                            speedChip(option)
                        }
                    }
                }
            } header: {
                Text("投放速度")
            }
        }
    }

    /// CPC 区：日期区间 + 时间范围（is_date==1）+ 地区（type 76）
    /// + CPC 单价 + 优先抢量 + 投放数量。
    private var cpcSection: some View {
        Group {
            Section {
                Button {
                    openDateSheet()
                } label: {
                    HStack {
                        Text("投放日期")
                        Spacer()
                        Text(areaTimeText.isEmpty ? "点击选择投放日期区间" : areaTimeText)
                            .foregroundColor(areaTimeText.isEmpty ? .secondary : .primary)
                    }
                }
                .disabled(!dateEditable)
                if !dateEditable {
                    HintText(text: "该类型仅可投当天")
                }
            } header: {
                Text("投放日期")
            }

            if isDateRequired {
                Section {
                    Button {
                        showTimeEditor = true
                    } label: {
                        HStack {
                            Text(timeListStr.isEmpty ? "点击选择投放时间范围" : timeListStr)
                                .foregroundColor(timeListStr.isEmpty ? .secondary : .primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                } header: {
                    Text("投放时间范围")
                }
            }

            if isRegionType {
                Section {
                    Button {
                        showRegionPicker = true
                    } label: {
                        HStack {
                            Text(regionText.isEmpty ? "点击选择投放地区" : regionText)
                                .foregroundColor(regionText.isEmpty ? .secondary : .primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    if let regionLoadError {
                        HintText(text: regionLoadError)
                    }
                } header: {
                    Text("投放地区")
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(String(format: "%.4f", unitPrice) + "元")
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(Color.blue, lineWidth: 1)
                            )
                            .foregroundColor(.blue)
                        Spacer()
                        if showAuctionEntry {
                            Button("优先抢量") { openAuction() }
                                .foregroundColor(.blue)
                        }
                    }
                    if let wait = waitCount {
                        Text(waitInlineText(wait))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else if let waitError {
                        Text("排队量查询失败（/PutTask/getWaitRank）：\(waitError)")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
            } header: {
                Text("CPC单价")
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    if !limitShortcuts.isEmpty {
                        HStack(spacing: 8) {
                            ForEach(Array(limitShortcuts.enumerated()), id: \.offset) { _, shortcut in
                                Button(shortcut) { limitNum = shortcut }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(
                                                limitNum == shortcut ? Color.blue : Color.gray.opacity(0.4),
                                                lineWidth: 1
                                            )
                                    )
                                    .foregroundColor(limitNum == shortcut ? .blue : .primary)
                            }
                        }
                    }
                    TextField("最小投放次数：\(limitMin)次/天", text: $limitNum)
                        .keyboardType(.numberPad)
                        .onChange(of: limitNum) { _ in
                            limitNum = limitNum.filter(\.isNumber)
                        }
                }
            } header: {
                Text("投放数量(次/天)")
            }
        }
    }

    private func speedChip(_ option: PutType.CpaOption) -> some View {
        let selected = option.listOrder == listOrder
        let label = "\(option.name ?? "")\(placementMoney(option.money ?? 0))元"
        return Button(label) { selectSpeedOption(option) }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(selected ? Color.blue : Color.gray.opacity(0.4), lineWidth: 1)
            )
            .foregroundColor(selected ? .blue : .primary)
    }

    private var urlLabel: String {
        switch selectedType?.type {
        case "60": return "生活号作品分享链接"
        case "108": return "淘宝/天猫店铺主页链接"
        default: return "投放链接"
        }
    }

    private var urlPlaceholder: String {
        switch selectedType?.type {
        case "60": return "请输入生活号作品分享链接"
        case "108": return "淘宝/天猫店铺主页链接"
        default: return "请输入https链接"
        }
    }

    /// 底部费用说明（SPEC §2.4 原文）。
    private var hintText: String {
        if isCPC {
            return "投放费用按照具体落地量收费，投放过程中的广告需要确保账户余额大于5元，否则会暂停投放"
        }
        if selectedType?.across == "1" {
            let parts = speedOptions.map {
                "\($0.name ?? "")投放收费\(placementMoney($0.money ?? 0))元"
            }.joined(separator: "，")
            var text = ""
            if !parts.isEmpty {
                text += "1. \(parts)。 若您投放广告后再升级投放速度，只需支付差价金额。\n"
            }
            text += "2.广告费提前预扣，若当天未投放完成， 顺延至第二天。"
            return text
        }
        return "广告费提前预扣，若当天未投放完成， 投放金额自动退回账户余额。"
    }

    /// 新增投放页内联版排队文案三档（SPEC §2.6 原文，含首尾空格已去掉）。
    private func waitInlineText(_ wait: Int) -> String {
        let notice = selectedType?.queueNumNotice ?? 0
        if wait == 0 {
            return "前方暂无排队链接,可马上投放"
        }
        if Double(wait) - notice > 0 {
            return "前方还有 \(wait) 条链接，等待时间长，加价可加快投放"
        }
        return "前方等待 \(wait) 条链接,等待时间较短"
    }

    // MARK: - 类型选择

    private var typePickerSheet: some View {
        NavigationStack {
            List(appState.putTypes, id: \.type) { type in
                Button {
                    showTypePicker = false
                    selectType(type)
                } label: {
                    HStack {
                        Text(type.name)
                            .foregroundColor(.primary)
                        if let mark = type.cornerMark, !mark.isEmpty {
                            Text(mark)
                                .font(.caption2)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.red)
                                .foregroundColor(.white)
                                .cornerRadius(3)
                        }
                        Spacer()
                        if type.type == selectedType?.type {
                            Image(systemName: "checkmark")
                                .foregroundColor(.blue)
                        }
                    }
                }
            }
            .navigationTitle("投放类型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showTypePicker = false }
                }
            }
        }
    }

    private func selectType(_ type: PutType) {
        guard type.type != selectedType?.type else { return }
        selectedType = type
        // 站方切换类型时的联动（watch on m.type，SPEC §2.4）：单价/档位/日期联动，
        // 创建模式下 is_today_put!="1" 时清空日期、时间、数量等字段。
        unitPrice = type.cpcPutMoney ?? 0
        actionMoney = (type.cpcAuction ?? 0) > 0 ? placementMoney(unitPrice) : ""
        if isCPA {
            if let first = speedOptions.first {
                listOrder = first.listOrder ?? "0"
                speedMoney = placementMoney(first.money ?? 0)
            } else {
                listOrder = "0"
                speedMoney = ""
            }
        } else {
            listOrder = "0"
            speedMoney = ""
        }
        if !effectiveIsEdit {
            if type.isTodayPut == "1" {
                if putTime.isEmpty { putTime = placementToday() }
            } else {
                putTime = ""
                endTime = ""
                homeURL = ""
                timeSegments = []
                timeListStr = ""
                limitNum = ""
                actionMoney = ""
                if type.isTodayPut == "2" {
                    listOrder = "0"
                }
            }
        }
        if case .create = mode {
            if type.type == "76" {
                selectedRegions = [RegionItem(["city_code": "1", "name": "全国"])]
            } else {
                selectedRegions = []
            }
        }
        waitCount = nil
        waitError = nil
        refreshWaitRankIfNeeded()
    }

    private func selectSpeedOption(_ option: PutType.CpaOption) {
        guard option.listOrder != listOrder else { return }
        // 编辑模式下升级到更贵档位时，先弹补差价确认（SPEC §9.8 原文）；
        // 新建/再次投放直接切换。
        if effectiveIsEdit,
           let newMoney = option.money,
           newMoney > (currentSpeedOption?.money ?? sourceTask?.unitPrice ?? 0) {
            pendingSpeedOption = option
            showSpeedConfirm = true
            return
        }
        applySpeedOption(option)
    }

    private func applySpeedOption(_ option: PutType.CpaOption) {
        listOrder = option.listOrder ?? "0"
        speedMoney = placementMoney(option.money ?? 0)
    }

    // MARK: - 日期选择

    private func openDateSheet() {
        draftStartDate = placementDate(from: putTime) ?? Date()
        draftEndDate = placementDate(from: endTime) ?? draftStartDate
        showDateSheet = true
    }

    private var datePickerSheet: some View {
        NavigationStack {
            Form {
                DatePicker(
                    isCPC ? "开始日期" : "投放日期",
                    selection: $draftStartDate,
                    in: datePickerRange,
                    displayedComponents: .date
                )
                if isCPC {
                    DatePicker(
                        "结束日期",
                        selection: $draftEndDate,
                        in: datePickerRange,
                        displayedComponents: .date
                    )
                }
            }
            .navigationTitle(isCPC ? "选择投放日期区间" : "选择投放日期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showDateSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        putTime = placementString(from: draftStartDate)
                        if isCPC {
                            endTime = placementString(from: max(draftEndDate, draftStartDate))
                        }
                        showDateSheet = false
                        refreshWaitRankIfNeeded()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - 优先抢量

    private func openAuction() {
        guard !putTime.isEmpty else {
            appState.toast("请先选投放日期")
            return
        }
        showAuction = true
    }

    private func refreshWaitRankIfNeeded() {
        guard isCPC,
              (selectedType?.cpcAuction ?? 0) > 0,
              !effectiveIsEdit,
              !putTime.isEmpty,
              let type = selectedType?.type else {
            waitCount = nil
            return
        }
        let money = actionMoney.isEmpty ? placementMoney(unitPrice) : actionMoney
        let date = putTime
        let id = sourceTask?.id ?? ""
        Task {
            do {
                let data = try await QuAPI.getWaitRank(id: id, type: type, actionMoney: money, putTime: date)
                let dict = anyDict(data) ?? [:]
                waitCount = anyInt(dict["wait"])
                waitError = nil
            } catch {
                // 内联排队量只是辅助信息：失败时隐藏数字、行内显示失败原因，
                // 不弹 toast 打断填表；弹窗里点“查看排队量”失败时会当场显示。
                if case APIError.sessionExpired = error { return }
                waitCount = nil
                waitError = error.localizedDescription
            }
        }
    }

    // MARK: - 类型标题查常见问题

    private func openTitleProblem() {
        guard let funPushId = selectedType?.funPushId, !funPushId.isEmpty else { return }
        titleProblemLoading = true
        Task {
            defer { titleProblemLoading = false }
            do {
                let data = try await QuAPI.problemList()
                var items: [ProblemItem] = []
                if let list = anyArray(data) {
                    items = list.compactMap { anyDict($0) }.map(ProblemItem.init)
                } else if let dict = anyDict(data), let list = anyArray(dict["list"]) {
                    items = list.compactMap { anyDict($0) }.map(ProblemItem.init)
                }
                if let found = items.first(where: { $0.id == funPushId }) {
                    appState.navigate(to: .problemDetail(found))
                } else {
                    appState.toast("未找到相关问题")
                }
            } catch {
                if case APIError.sessionExpired = error { return }
                appState.toast("常见问题加载失败（/Public/getList）：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 批量创建入口（Le 校验，SPEC §2.5）

    private func openBatch() {
        if name.trimmingCharacters(in: .whitespaces).isEmpty {
            appState.toast("请输入名字")
            return
        }
        if putTime.isEmpty {
            appState.toast("请输入投放日期")
            return
        }
        if isCPC, timeListStr.isEmpty, isDateRequired {
            appState.toast("请选择投放时间范围")
            return
        }
        showBatch = true
    }

    // MARK: - 提交（Qe，SPEC §2.5 顺序）

    private func submit() {
        guard !submitting else { return }
        // 新建/再次投放：余额 <3 先弹余额不足去充值（编辑只改已有投放，不拦）。
        if !effectiveIsEdit, appState.isLowBalance {
            showLowBalance = true
            return
        }
        if selectedType?.type == "10", !url.contains("https://m.tb.cn/h.") {
            appState.toast("请输入https://m.tb.cn/h.开头的链接")
            return
        }
        if selectedType?.type == "12", !url.contains("https://ur.alipay.com/") {
            appState.toast("请输入https://ur.alipay.com/开头的链接")
            return
        }
        if isCPC {
            if timeListStr.isEmpty, isDateRequired {
                appState.toast("请选择投放时间范围")
                return
            }
            if limitNum.isEmpty {
                appState.toast("请选择投放数量")
                return
            }
        }
        if selectedType?.type == "60",
           homeURL.trimmingCharacters(in: .whitespaces).isEmpty {
            appState.toast("请输入生活号主页分享链接")
            return
        }
        if name.trimmingCharacters(in: .whitespaces).isEmpty {
            appState.toast("请输入名字")
            return
        }
        var form = buildListDate()
        // 再次投放：CPC 且 is_date!=1 且 time_list 为空时默认全天；
        // 此时无 end_time 先弹「请选择投放日期结束时间」（SPEC §2.2）。
        if effectiveIsRepeat, isCPC, !isDateRequired, form["time_list"] == nil {
            if endTime.isEmpty {
                appState.toast("请选择投放日期结束时间")
                return
            }
            form["time_list"] = "[[\"000000\",\"235959\"]]"
        }
        if isCPC, !effectiveIsEdit {
            Task { await submitWithMultiCheck(form: form) }
        } else {
            Task { await doSubmit(form: form) }
        }
    }

    /// CPC 新建/再次投放前调多任务检查（SPEC §3.4：CPC 先调 checkMultiTask）。
    private func submitWithMultiCheck(form: [String: String]) async {
        do {
            let data = try await QuAPI.checkMultiTask()
            let dict = anyDict(data) ?? [:]
            let multi = anyBool(dict["multi"]) ?? false
            if multi {
                multiTaskCount = anyInt(dict["task_count"]) ?? 0
                showMultiTaskAlert = true
                return
            }
            await doSubmit(form: form)
        } catch {
            if case APIError.sessionExpired = error { return }
            appState.toast("多任务检查失败（/PutTask/checkMultiTask）：\(error.localizedDescription)")
        }
    }

    private func doSubmit(form: [String: String]) async {
        submitting = true
        defer { submitting = false }
        do {
            if effectiveIsEdit, let task = sourceTask {
                var editForm = form
                editForm["id"] = task.id
                _ = try await QuAPI.editPutTask(form: editForm)
                appState.toast("保存成功")
                if !appState.navPath.isEmpty { appState.navPath.removeLast() }
            } else {
                _ = try await QuAPI.createPutTask(form: form)
                appState.toast("添加成功")
                clearForm()
                appState.popToRoot()
            }
        } catch {
            if case APIError.sessionExpired = error { return }
            appState.toast(error.localizedDescription)
        }
    }

    private func cancelTask() {
        guard let task = sourceTask else { return }
        Task {
            do {
                _ = try await QuAPI.changeTaskStatus(id: task.id, status: "0")
                appState.toast("取消成功")
                if !appState.navPath.isEmpty { appState.navPath.removeLast() }
            } catch {
                if case APIError.sessionExpired = error { return }
                appState.toast(error.localizedDescription)
            }
        }
    }

    private func clearForm() {
        name = ""
        putTime = ""
        endTime = ""
        url = ""
        homeURL = ""
        listOrder = "0"
        limitNum = ""
        timeSegments = []
        timeListStr = ""
        actionMoney = ""
        speedMoney = ""
        selectedRegions = []
        waitCount = nil
        waitError = nil
    }

    // MARK: - 提交体（18 个 listDate 字段，SPEC §2.1）

    private func cpcMoneyForSubmit() -> String {
        actionMoney.isEmpty ? placementMoney(unitPrice) : actionMoney
    }

    private func timeListJSON() -> String? {
        guard !timeSegments.isEmpty else { return nil }
        let pairs = timeSegments.map {
            [placementCompact($0.start), placementCompact($0.end)]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: pairs),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    private func rebuildTimeListText() {
        timeListStr = timeSegments
            .map { "\($0.start) 至 \($0.end)" }
            .joined(separator: "；")
    }

    private func buildListDate() -> [String: String] {
        var form: [String: String] = [:]
        form["name"] = name
        form["put_time"] = putTime
        form["url"] = url
        form["list_order"] = listOrder
        form["type"] = selectedType?.type ?? ""
        form["across"] = selectedType?.across ?? "1"
        form["limit_num"] = isCPC ? limitNum : ""
        form["put_area_time"] = isCPC ? areaTimeText : ""
        form["end_time"] = isCPC ? endTime : ""
        form["put_type"] = selectedType?.billingMethod ?? ""
        // 数组字段按 web 的数组语义以索引键提交（见文件头注释）。
        let flat = timeSegments.flatMap {
            [placementCompact($0.start), placementCompact($0.end)]
        }
        for (index, value) in flat.enumerated() {
            form["time_list_all[\(index)]"] = value
        }
        if let json = timeListJSON() {
            form["time_list"] = json
        }
        form["time_list_str"] = timeListStr
        form["home_url"] = homeURL
        form["action_money"] = actionMoney
        form["speed_money"] = speedMoney
        form["cpc_money"] = cpcMoneyForSubmit()
        if isRegionType {
            for (index, region) in selectedRegions.enumerated() {
                form["city_code[\(index)]"] = region.code
            }
        }
        return form
    }

    // MARK: - 加载与回填

    private func setup(forceReload: Bool = false) async {
        loadingTypes = true
        loadError = nil
        if forceReload {
            appState.putTypes = []
        }
        await appState.loadDictionariesIfNeeded()
        if appState.putTypes.isEmpty {
            do {
                let data = try await QuAPI.getPutType()
                if let list = anyArray(data) {
                    appState.putTypes = list.compactMap { anyDict($0) }.map(PutType.init)
                } else if let dict = anyDict(data), let list = anyArray(dict["list"]) {
                    appState.putTypes = list.compactMap { anyDict($0) }.map(PutType.init)
                }
            } catch {
                if case APIError.sessionExpired = error {
                    loadingTypes = false
                    return
                }
                loadError = "投放类型加载失败（/PutTask/getPutType）：\(error.localizedDescription)"
            }
        }
        if appState.putTypes.isEmpty, loadError == nil {
            loadError = "投放类型为空（/PutTask/getPutType 未返回数据）"
        }
        loadingTypes = false
        guard loadError == nil else { return }
        Task { await loadRegions() }
        Task { await appState.refreshUserInfo() } // 提交前余额判断用最新余额
        switch mode {
        case .create:
            selectedType = appState.defaultPutType
            applyInitialCreateDefaults()
        case .edit(let task), .repeatTask(let task):
            prefill(task: task)
        }
    }

    private func applyInitialCreateDefaults() {
        guard let type = selectedType else { return }
        unitPrice = type.cpcPutMoney ?? 0
        actionMoney = (type.cpcAuction ?? 0) > 0 ? placementMoney(unitPrice) : ""
        if isCPA {
            if let first = speedOptions.first {
                listOrder = first.listOrder ?? "0"
                speedMoney = placementMoney(first.money ?? 0)
            }
        }
        if type.isTodayPut == "1" {
            putTime = placementToday()
        }
        if type.type == "76" {
            selectedRegions = [RegionItem(["city_code": "1", "name": "全国"])]
        }
    }

    private func prefill(task: TaskItem) {
        var type = appState.putType(for: task.type)
        if type == nil {
            if isEdit {
                // 类型已下架：弹提示并转成再次投放（任务要求；JS 原代码该分支会抛错）。
                appState.toast("该类型已下架")
                convertedToRepeat = true
            }
            type = appState.defaultPutType
        }
        guard let resolved = type else { return }
        selectedType = resolved
        let raw = task.raw
        name = task.name ?? ""
        url = task.url ?? ""
        homeURL = task.homeURL ?? ""
        limitNum = task.limitNum.map(String.init)
            ?? anyString(raw["limit_num"]) ?? ""
        putTime = task.putTime ?? task.putDate
            ?? anyString(raw["Time"]) ?? anyString(raw["start_time_area"]) ?? ""
        endTime = task.endTime ?? anyString(raw["end_time_area"]) ?? ""
        // 单价：编辑回填的 cpc_money 优先，其次列表项单价，其次类型默认价。
        if let cpc = anyDouble(raw["cpc_money"]) {
            unitPrice = cpc
        } else if let unit = task.unitPrice {
            unitPrice = unit
        } else {
            unitPrice = resolved.cpcPutMoney ?? 0
        }
        actionMoney = anyString(raw["action_money"])
            ?? ((resolved.cpcAuction ?? 0) > 0 ? placementMoney(unitPrice) : "")
        if isCPA {
            listOrder = task.listOrder ?? anyString(raw["order"])
                ?? speedOptions.first?.listOrder ?? "0"
            speedMoney = placementMoney(currentSpeedOption?.money
                ?? anyDouble(raw["speed_money"]) ?? 0)
        } else {
            listOrder = task.listOrder ?? anyString(raw["order"]) ?? "0"
            speedMoney = anyString(raw["speed_money"]) ?? ""
        }
        timeSegments = segmentsFromRaw(raw["time_list"])
        rebuildTimeListText()
        // 地区：先记下代码，等 getRegion 回来后再按代码匹配（内置 5 个可先匹配）。
        let codes = regionCodesFromRaw(raw["city_code"])
        if resolved.type == "76" {
            if codes.isEmpty {
                selectedRegions = [RegionItem(["city_code": "1", "name": "全国"])]
            } else {
                applyRegionCodes(codes)
                pendingRegionCodes = codes
            }
        }
        if effectiveIsRepeat {
            rollDatesForward()
        }
        refreshWaitRankIfNeeded()
    }

    /// 再次投放日期顺延（SPEC §2.2）：原 put_time 当天 23:59:59 早于今天则改今天，
    /// 否则 +1 天；end_time 有值时同样顺延；put_area_time 由 putTime/endTime 派生。
    private func rollDatesForward() {
        let today = Calendar.current.startOfDay(for: Date())
        if let put = placementDate(from: putTime) {
            let putDay = Calendar.current.startOfDay(for: put)
            putTime = placementString(from: putDay < today ? today : placementDay(byAdding: 1, to: putDay))
        } else {
            putTime = placementToday()
        }
        if !endTime.isEmpty, let end = placementDate(from: endTime) {
            let endDay = Calendar.current.startOfDay(for: end)
            endTime = placementString(from: endDay < today ? today : placementDay(byAdding: 1, to: endDay))
        }
    }

    /// raw time_list 可能是 JSON 字符串，也可能是数组。
    private func segmentsFromRaw(_ value: Any?) -> [TimeSegment] {
        var pairs: [[String]] = []
        if let text = anyString(value),
           let data = text.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [[String]] {
            pairs = parsed
        } else if let array = value as? [[String]] {
            pairs = array
        } else if let array = value as? [Any] {
            pairs = array.compactMap { item in
                (item as? [Any])?.compactMap { anyString($0) }
            }
        }
        return pairs.compactMap { pair -> TimeSegment? in
            guard pair.count == 2 else { return nil }
            let start = placementHMS(placementCompactSeconds(pair[0]))
            let end = placementHMS(placementCompactSeconds(pair[1]))
            return TimeSegment(start: start, end: end)
        }
    }

    /// "HHMMSS" 或 "HH:mm:ss" → 秒数。
    private func placementCompactSeconds(_ text: String) -> Int {
        if text.contains(":") { return placementSeconds(text) }
        let digits = text.padding(toLength: 6, withPad: "0", startingAt: 0)
        let h = Int(digits.prefix(2)) ?? 0
        let m = Int(digits.dropFirst(2).prefix(2)) ?? 0
        let s = Int(digits.dropFirst(4).prefix(2)) ?? 0
        return h * 3600 + m * 60 + s
    }

    /// raw city_code 可能是数组，也可能是逗号分隔字符串。
    private func regionCodesFromRaw(_ value: Any?) -> [String] {
        if let array = value as? [Any] {
            return array.compactMap { anyString($0) }
        }
        if let text = anyString(value) {
            return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return []
    }

    private func applyRegionCodes(_ codes: [String]) {
        let matched = codes.compactMap { code in
            allRegions.first { $0.code == code }
        }
        if !matched.isEmpty {
            selectedRegions = matched
        }
    }

    private func loadRegions() async {
        do {
            let data = try await QuAPI.getRegion()
            var list: [RegionItem] = []
            if let array = anyArray(data) {
                list = array.compactMap { anyDict($0) }.map(RegionItem.init)
            } else if let dict = anyDict(data), let array = anyArray(dict["list"]) {
                list = array.compactMap { anyDict($0) }.map(RegionItem.init)
            }
            var merged = Self.builtinRegions
            for item in list where !merged.contains(where: { $0.code == item.code }) {
                merged.append(item)
            }
            allRegions = merged
            regionLoadError = nil
            if let codes = pendingRegionCodes {
                applyRegionCodes(codes)
                pendingRegionCodes = nil
            }
        } catch {
            if case APIError.sessionExpired = error { return }
            regionLoadError = "地区加载失败（/Public/getRegion）：\(error.localizedDescription)"
            appState.toast("地区加载失败（/Public/getRegion），仅可选择内置地区")
        }
    }
}

// MARK: - 投放时间范围编辑器（多段，SPEC §2.6）

struct TimeRangeEditorSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let initialSegments: [TimeSegment]
    let onCommit: ([TimeSegment]) -> Void

    @State private var segments: [TimeSegment]
    @State private var startDate: Date
    @State private var endDate: Date

    init(initialSegments: [TimeSegment], onCommit: @escaping ([TimeSegment]) -> Void) {
        self.initialSegments = initialSegments
        self.onCommit = onCommit
        _segments = State(initialValue: initialSegments)
        let today = Calendar.current.startOfDay(for: Date())
        _startDate = State(initialValue: today)
        _endDate = State(initialValue: Calendar.current.date(
            bySettingHour: 23, minute: 59, second: 59, of: today
        ) ?? today)
    }

    var body: some View {
        NavigationStack {
            Form {
                if !segments.isEmpty {
                    Section("已选时间范围") {
                        ForEach(segments) { segment in
                            HStack {
                                Text("\(segment.start) 至 \(segment.end)")
                                Spacer()
                                Button {
                                    segments.removeAll { $0.id == segment.id }
                                } label: {
                                    Image(systemName: "xmark.circle")
                                        .foregroundColor(.red)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                Section("添加时间范围") {
                    DatePicker("开始时间", selection: $startDate, displayedComponents: .hourAndMinute)
                    DatePicker("结束时间", selection: $endDate, displayedComponents: .hourAndMinute)
                    Button("添加") { addSegment() }
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .navigationTitle("选择时间范围")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        if segments.isEmpty {
                            appState.toast("请至少选择一个时间范围")
                            return
                        }
                        onCommit(segments)
                        dismiss()
                    }
                }
            }
        }
    }

    private func secondsOfDay(_ date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60
    }

    private func addSegment() {
        let start = secondsOfDay(startDate)
        var end = secondsOfDay(endDate)
        // 站方默认段是 00:00:00–23:59:59；小时分钟选择器到 23:59 时补 59 秒。
        let endParts = Calendar.current.dateComponents([.hour, .minute], from: endDate)
        if endParts.hour == 23, endParts.minute == 59 { end += 59 }
        if end <= start {
            appState.toast("结束时间必须晚于开始时间")
            return
        }
        for segment in segments {
            let n = placementSeconds(segment.start)
            let s = placementSeconds(segment.end)
            if (start >= n && start < s) || (end > n && end <= s) || (start <= n && end >= s) {
                appState.toast("时间范围不能重叠")
                return
            }
        }
        segments.append(TimeSegment(start: placementHMS(start), end: placementHMS(end)))
        appState.toast("已添加时间范围")
    }
}

// MARK: - 投放地区选择器（全国与其他地区互斥多选，SPEC §2.4）

struct RegionPickerSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Binding var selected: [RegionItem]
    let allRegions: [RegionItem]
    let loadError: String?
    let onRetryLoad: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if let loadError {
                    Section {
                        Text(loadError)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        Button("重新加载地区") { onRetryLoad() }
                    }
                }
                Section {
                    ForEach(allRegions) { region in
                        Button {
                            toggle(region)
                        } label: {
                            HStack {
                                Text(region.name)
                                    .foregroundColor(.primary)
                                Spacer()
                                if selected.contains(where: { $0.code == region.code }) {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.blue)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("选择投放地区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        if selected.isEmpty {
                            appState.toast("请选择地区")
                            return
                        }
                        dismiss()
                    }
                }
            }
        }
    }

    private func toggle(_ region: RegionItem) {
        if region.code == "1" {
            // 选全国清空其他。
            selected = [region]
            return
        }
        selected.removeAll { $0.code == "1" }
        if let index = selected.firstIndex(where: { $0.code == region.code }) {
            selected.remove(at: index)
        } else {
            selected.append(region)
        }
    }
}

// MARK: - 优先抢量弹窗（SPEC §2.6 Te 校验 + §9.4 排队文案）

struct AuctionSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let unitPrice: Double // J.value[0]：当前单价
    let priceFloor: Double // 竞价下限：类型 cpc_put_money
    let cpcAuction: Double // 当前竞价值，决定允许的小数位
    let queueNumNotice: Double
    let putTime: String
    let type: String
    let taskId: String
    let initialMoney: String
    let onConfirm: (String) -> Void

    @State private var input: String = ""
    @State private var wait: Int?
    @State private var waitError: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("默认单价\(fmt3(unitPrice))/次点击，高于\(fmt3(unitPrice))可优先拿量")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    TextField("请输入加价金额", text: $input)
                        .keyboardType(.decimalPad)
                    Button("查看排队量") { fetchWait() }
                        .disabled(busy)
                    if busy {
                        ProgressView()
                    } else if let wait {
                        Text(waitPopupText(wait))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else if let waitError {
                        Text("查询排队量失败（/PutTask/getWaitRank）：\(waitError)")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                } header: {
                    Text("优先抢量")
                }
            }
            .navigationTitle("优先抢量")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") { confirm() }
                }
            }
        }
        .onAppear { input = initialMoney }
        .presentationDetents([.medium])
    }

    /// 弹窗版排队文案三档（SPEC §9.4 原文，首尾空格已去掉）。
    private func waitPopupText(_ wait: Int) -> String {
        if wait == 0 {
            return "前方暂无排队,可马上投放"
        }
        if Double(wait) - queueNumNotice > 0 {
            return "前方还有 \(wait) 条链接，等待时间长，加价可加快投放"
        }
        return "前方等待 \(wait) 条链接,等待时间较短"
    }

    private func fetchWait() {
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty else {
            appState.toast("请输入")
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                let data = try await QuAPI.getWaitRank(
                    id: taskId, type: type, actionMoney: input, putTime: putTime
                )
                let dict = anyDict(data) ?? [:]
                wait = anyInt(dict["wait"])
                waitError = nil
            } catch {
                if case APIError.sessionExpired = error { return }
                wait = nil
                waitError = error.localizedDescription
            }
        }
    }

    /// Te 三条校验（SPEC §2.6 原文）；任一失败都重置金额、不关弹窗。
    private func confirm() {
        let text = input.trimmingCharacters(in: .whitespaces)
        guard let money = Double(text), money > 0 else {
            resetToUnitPrice()
            appState.toast("竞价金额不能小于等于0")
            return
        }
        if money < priceFloor {
            resetToUnitPrice()
            appState.toast("竞价金额不能小于\(placementMoney(priceFloor))")
            return
        }
        let allowed = placementDecimalPlaces(cpcAuction)
        if placementInputDecimals(text) > allowed {
            let rounded = String(format: "%.\(allowed)f", money)
            input = rounded
            appState.toast("小数点后最多只能输入\(allowed)位")
            return
        }
        onConfirm(text)
        dismiss()
    }

    private func resetToUnitPrice() {
        input = placementMoney(unitPrice)
    }
}

// MARK: - 批量创建（SPEC §1，弹窗「批量新建」）

struct BatchRow: Identifiable {
    var id = UUID()
    var url = ""
    var homeURL = ""
    var limitNum = ""
    var listOrder = ""
    var selected = false
}

struct BatchCreateSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let putType: PutType
    let listDate: [String: String]
    let speedOptions: [PutType.CpaOption]
    let cpcMoney: Double
    let onSuccess: () -> Void

    @State private var rows: [BatchRow] = []
    @State private var newURL = ""
    @State private var newHomeURL = ""
    @State private var newNum = ""
    @State private var newListOrder = ""
    @State private var showPicker = false
    @State private var shareURL: URL?
    @State private var showShare = false
    @State private var downloadingTemplate = false
    @State private var submitting = false
    @State private var showClearConfirm = false

    private var isCPA: Bool { putType.billingMethod == "1" }
    private var isType60: Bool { putType.type == "60" }

    /// 三份 CDN 模板（SPEC §1.1，条件按代码原样）。
    private var templateURL: URL? {
        let base = "https://cdn.yundps.com/file/2025/11/20/"
        let file: String
        if isCPA {
            file = "64a6f6a6c5c671fd30aa2a2e2463c3c0.xlsx"
        } else if isType60 {
            file = "ac6828936f1e3011d33ca0229190519d.xlsx"
        } else {
            file = "1c300b802d2aba654cd0afc8ebd5be77.xlsx"
        }
        return URL(string: base + file)
    }

    private var totalCost: Double {
        rows.reduce(0) { $0 + cost(of: $1) }
    }

    /// 费用预估（SPEC §1.4）：CPA 取档位 money；CPC 取 cpc_money×数量（2 位小数显示）。
    private func cost(of row: BatchRow) -> Double {
        if isCPA {
            return speedOptions.first { $0.listOrder == row.listOrder }?.money ?? 0
        }
        return cpcMoney * Double(Int(row.limitNum) ?? 0)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Form {
                    Section {
                        manualAddInputs
                    } header: {
                        Text("逐条添加")
                    }

                    Section {
                        HStack(spacing: 12) {
                            Button("上传模板") { showPicker = true }
                            Button("下载模板") { downloadTemplate() }
                                .disabled(downloadingTemplate)
                            Spacer()
                            Button("一键清除") { clearSelected() }
                                .foregroundColor(.red)
                        }
                        .font(.subheadline)
                        if downloadingTemplate {
                            ProgressView("模板下载中…")
                        }
                    }

                    if rows.isEmpty {
                        Section {
                            EmptyStateView(message: "暂无数据，可逐条添加或上传模板导入")
                        }
                    } else {
                        Section {
                            ForEach($rows) { $row in
                                batchRowView($row)
                            }
                        } header: {
                            Text("待创建（\(rows.count)/30）")
                        }
                    }
                }

                HStack {
                    Text("共\(rows.count)条，预计总费用 ¥\(fmt2(totalCost))")
                        .font(.subheadline)
                    Spacer()
                    Button {
                        submitBatch()
                    } label: {
                        if submitting {
                            ProgressView()
                        } else {
                            Text("立即提交")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(submitting)
                }
                .padding()
                .background(Color(.systemBackground))
            }
            .navigationTitle("批量新建")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(isPresented: $showPicker) {
                DocumentPicker { url in
                    showPicker = false
                    handlePickedFile(url)
                }
            }
            .sheet(isPresented: $showShare) {
                if let shareURL {
                    ActivityView(items: [shareURL])
                }
            }
            .alert("提示", isPresented: $showClearConfirm) {
                Button("取消") { appState.toast("已取消删除") }
                Button("确定", role: .destructive) {
                    rows.removeAll { $0.selected }
                    appState.toast("选中的数据已清除")
                }
            } message: {
                let count = rows.filter(\.selected).count
                Text("确定要删除选中的 \(count) 条数据吗？")
            }
            .overlay {
                if submitting {
                    ZStack {
                        Color.black.opacity(0.3).ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("上传中，请稍后...")
                                .font(.subheadline)
                                .foregroundColor(.white)
                        }
                        .padding(24)
                        .background(Color.black.opacity(0.7))
                        .cornerRadius(12)
                    }
                }
            }
        }
        .onAppear {
            newListOrder = listDate["list_order"] ?? "0"
        }
    }

    // MARK: - 手动逐条添加

    @ViewBuilder
    private var manualAddInputs: some View {
        if isCPA {
            TextField("请输入链接", text: $newURL)
                .keyboardType(.URL)
                .autocapitalization(.none)
                .disableAutocorrection(true)
            Picker("投放速度", selection: $newListOrder) {
                Text("请选择投放速度").tag("")
                ForEach(Array(speedOptions.enumerated()), id: \.offset) { _, option in
                    Text("\(option.name ?? "")\(placementMoney(option.money ?? 0))元")
                        .tag(option.listOrder ?? "")
                }
            }
            .pickerStyle(.menu)
            Button("新增") { addRow() }
                .frame(maxWidth: .infinity, alignment: .center)
        } else {
            if isType60 {
                TextField("请输入生活号主页分享链接", text: $newHomeURL)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                TextField("请输入生活号作品分享链接", text: $newURL)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
            } else {
                TextField("请输入链接", text: $newURL)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
            }
            TextField("请输入投放量", text: $newNum)
                .keyboardType(.numberPad)
                .onChange(of: newNum) { _ in
                    newNum = newNum.filter(\.isNumber)
                }
            Button("新增") { addRow() }
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func addRow() {
        guard rows.count < 30 else {
            appState.toast("最多只能添加30条数据")
            return
        }
        if isCPA {
            guard !newURL.trimmingCharacters(in: .whitespaces).isEmpty,
                  !newListOrder.isEmpty else {
                appState.toast("请先输入正确的链接和投放速度")
                return
            }
            rows.append(BatchRow(url: newURL, listOrder: newListOrder))
        } else if isType60 {
            guard !newURL.trimmingCharacters(in: .whitespaces).isEmpty,
                  !newHomeURL.trimmingCharacters(in: .whitespaces).isEmpty,
                  let num = Int(newNum), num >= 1 else {
                appState.toast("请先输入正确的链接和投放量")
                return
            }
            rows.append(BatchRow(url: newURL, homeURL: newHomeURL, limitNum: newNum))
        } else {
            guard !newURL.trimmingCharacters(in: .whitespaces).isEmpty,
                  let num = Int(newNum), num >= 1 else {
                appState.toast("请先输入正确的链接和投放量")
                return
            }
            rows.append(BatchRow(url: newURL, limitNum: newNum))
        }
        newURL = ""
        newHomeURL = ""
        newNum = ""
        newListOrder = ""
    }

    private func batchRowView(_ row: Binding<BatchRow>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button {
                    row.selected.wrappedValue.toggle()
                } label: {
                    Image(systemName: row.selected.wrappedValue
                        ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(row.selected.wrappedValue ? .blue : .secondary)
                }
                .buttonStyle(.plain)
                TextField(
                    putType.type == "64" ? "生活号主页分享链接" : "投放链接",
                    text: row.url
                )
                .keyboardType(.URL)
                .autocapitalization(.none)
                .disableAutocorrection(true)
                Spacer()
                Button {
                    rows.removeAll { $0.id == row.id }
                } label: {
                    Image(systemName: "trash")
                        .foregroundColor(.red)
                }
                .buttonStyle(.plain)
            }
            if isType60 {
                TextField("生活号主页分享链接", text: row.homeURL)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
            }
            HStack {
                if isCPA {
                    Picker("投放速度", selection: row.listOrder) {
                        ForEach(Array(speedOptions.enumerated()), id: \.offset) { _, option in
                            Text("\(option.name ?? "")\(placementMoney(option.money ?? 0))元")
                                .tag(option.listOrder ?? "")
                        }
                    }
                    .pickerStyle(.menu)
                } else {
                    TextField("投放数量(次/天)", text: row.limitNum)
                        .keyboardType(.numberPad)
                }
                Spacer()
                Text("¥\(fmt2(cost(of: row.wrappedValue)))")
                    .font(.subheadline)
            }
        }
        .font(.subheadline)
    }

    private func clearSelected() {
        guard rows.contains(where: \.selected) else {
            appState.toast("请先选择要清除的数据")
            return
        }
        showClearConfirm = true
    }

    // MARK: - 导入（xlsx / csv / txt）

    private func handlePickedFile(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        guard ["csv", "txt", "xlsx", "xls"].contains(ext) else {
            appState.toast("格式错误，请删除后重新上传!")
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            appState.toast("文件读取失败，请重试")
            return
        }
        if ext == "xlsx" || ext == "xls" {
            do {
                importRows(try XLSXParser.parseRows(data: data))
            } catch {
                // .xls（BIFF 二进制）原生解析不支持，同样走这句提示。
                appState.toast(error.localizedDescription)
            }
        } else {
            importRows(CSVParser.parseRows(data: data))
        }
    }

    /// 表头映射（SPEC §1.2 原文）；导入后 CPA 每条 list_order 取当前档位。
    private func importRows(_ parsed: [[String]]) {
        guard let header = parsed.first else {
            appState.toast("格式错误，请删除后重新上传!")
            return
        }
        func column(_ name: String) -> Int? { header.firstIndex(of: name) }
        let urlColumn = column(isType60 ? "生活号作品分享链接" : "投放链接")
        guard let urlCol = urlColumn else {
            appState.toast("格式错误，请删除后重新上传!")
            return
        }
        let numCol = column("投放数量(次/天)")
        let homeCol = column("生活号主页分享链接")
        func value(_ row: [String], _ col: Int?) -> String {
            guard let col, col < row.count else { return "" }
            return row[col]
        }
        var imported: [BatchRow] = []
        for row in parsed.dropFirst() {
            if isCPA {
                imported.append(BatchRow(
                    url: value(row, urlCol),
                    listOrder: listDate["list_order"] ?? "0"
                ))
            } else if isType60 {
                imported.append(BatchRow(
                    url: value(row, urlCol),
                    homeURL: value(row, homeCol),
                    limitNum: value(row, numCol)
                ))
            } else {
                imported.append(BatchRow(
                    url: value(row, urlCol),
                    limitNum: value(row, numCol)
                ))
            }
        }
        imported.removeAll { $0.url.isEmpty && $0.homeURL.isEmpty && $0.limitNum.isEmpty }
        rows.append(contentsOf: imported)
        if rows.count > 30 {
            rows = Array(rows.prefix(30))
            appState.toast("当前数据超过30条，仅处理前30条")
        }
    }

    // MARK: - 模板下载与提交

    private func downloadTemplate() {
        guard let url = templateURL else { return }
        downloadingTemplate = true
        Task {
            defer { downloadingTemplate = false }
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent(url.lastPathComponent)
                try data.write(to: dest)
                shareURL = dest
                showShare = true
            } catch {
                if case APIError.sessionExpired = error { return }
                appState.toast("模板下载失败：\(error.localizedDescription)")
            }
        }
    }

    private func submitBatch() {
        guard !rows.isEmpty else {
            appState.toast("数据不能为空")
            return
        }
        let urlData: [[String: String]]
        if isCPA {
            urlData = rows.map { ["url": $0.url, "list_order": $0.listOrder] }
        } else if isType60 {
            urlData = rows.map {
                ["url": $0.url, "home_url": $0.homeURL, "limit_num": $0.limitNum]
            }
        } else {
            urlData = rows.map { ["url": $0.url, "limit_num": $0.limitNum] }
        }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: urlData),
              let json = String(data: jsonData, encoding: .utf8) else {
            appState.toast("数据编码失败，请重试")
            return
        }
        var form = listDate
        form["urlData"] = json
        submitting = true
        Task {
            defer { submitting = false }
            do {
                let data = try await QuAPI.batchCreate(form: form)
                let dict = anyDict(data) ?? [:]
                let errorNum = anyInt(dict["errorNum"]) ?? 0
                let successNum = anyInt(dict["successNum"]) ?? 0
                if errorNum <= 0 {
                    appState.toast("添加成功")
                    rows = []
                    onSuccess()
                } else {
                    // successLine 是 1-based 成功行号：只保留失败行。
                    let successLines = (anyArray(dict["successLine"]) ?? [])
                        .compactMap { anyInt($0) }
                    let successIndexes = Set(successLines.map { $0 - 1 })
                    rows = rows.enumerated()
                        .filter { !successIndexes.contains($0.offset) }
                        .map(\.element)
                    appState.toast("\(successNum)条创建成功，\(errorNum)条创建失败")
                }
            } catch {
                if case APIError.sessionExpired = error { return }
                appState.toast(error.localizedDescription)
            }
        }
    }
}

// MARK: - 系统文件选择器（.csv/.txt/.xlsx/.xls，单文件）

struct DocumentPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let types = ["csv", "txt", "xlsx", "xls"]
            .compactMap { UTType(filenameExtension: $0) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onPick: (URL) -> Void

        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(
            _ controller: UIDocumentPickerViewController,
            didPickDocumentsAt urls: [URL]
        ) {
            if let url = urls.first { onPick(url) }
        }
    }
}
