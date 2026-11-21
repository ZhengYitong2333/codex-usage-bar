import SwiftUI
import AppKit

enum SettingsSource: String, CaseIterable {
    case codex = "Codex", openCode = "OpenCode", deepSeek = "DeepSeek", claude = "Claude"

    var icon: String {
        switch self {
        case .codex: return "terminal"
        case .openCode: return "curlybraces"
        case .claude: return "sparkle"
        case .deepSeek: return "creditcard"
        }
    }

    var subtitle: String {
        switch self {
        case .codex: return "账户额度与每日用量"
        case .openCode: return "Go 额度与本机统计"
        case .claude: return "Claude Code 订阅额度"
        case .deepSeek: return "开放平台账户"
        }
    }

    var visibility: WritableKeyPath<Preferences, Bool> {
        switch self {
        case .codex: return \.show_codex
        case .openCode: return \.show_opencode
        case .claude: return \.show_claude
        case .deepSeek: return \.show_deepseek
        }
    }
}

enum SourcePane: String, CaseIterable {
    case account = "账户与数据"
    case display = "显示"
}

@MainActor final class SettingsStore: ObservableObject {
    @Published var sourcePane = SourcePane.account
    @Published var hoveredPage: String?
    @Published var selectedTab = CommandLine.arguments.contains("--appearance") ? "appearance" : SettingsSource.codex.rawValue
    @Published var catalog: [MenuBarMetric] = []
    @Published var draft = Preferences() {
        didSet {
            guard settingsLoaded, draft != oldValue else { return }
            message = ""
            failed = false
        }
    }
    @Published var saved = Preferences()
    @Published var busy = false
    @Published private(set) var availableWindows: Set<String> = ["primary", "secondary"]
    @Published private(set) var probingAvailability = false
    @Published private(set) var availabilityKnown = false
    @Published var message = ""
    @Published var failed = false
    @Published private(set) var settingsLoaded = false
    let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/CodexUsage")

    init() {
        do {
            let payload = try SettingsPayload.load()
            draft = payload.settings
            catalog = payload.metrics
            saved = draft
            settingsLoaded = true
            selectVisiblePage()
        } catch {
            message = "无法读取设置，请检查本机安装后重新打开。"
            failed = true
        }
        #if DEBUG
        if CommandLine.arguments.contains("--preview") {
            selectedTab = "appearance"
            draft.menu_bar_items = catalog.filter { !$0.automatic }.map(\.id)
            saved = draft
            return
        }
        #endif

    }

    var sources: [SettingsSource] {
        SettingsSource.allCases.filter { draft[keyPath: $0.visibility] }
    }

    func selectVisiblePage() {
        if let current = SettingsSource(rawValue: selectedTab), !sources.contains(current) {
            selectedTab = sources.first?.rawValue ?? "general"
        }
    }

    func restoreDefaults() {
        do {
            draft = try SettingsPayload.load(defaults: true).settings
            draft.useAvailableWindow(availableWindows)
            windowPickedDuringProbe = false
            message = "默认值已填入，点击保存以应用"
            failed = false
        } catch {
            message = "无法读取默认设置，请检查本机安装。"
            failed = true
        }
    }

    func canSelect(_ window: String) -> Bool { availableWindows.contains(window) }

    func quotaLabel(_ key: String) -> String {
        catalog.first { $0.meter == key }?.quotaLabel ?? "额度"
    }

    /// Set while the user changes the window, so a late probe does not override it.
    var windowPickedDuringProbe = false

    func refreshAvailability() async {
        probingAvailability = true
        let script = support.appendingPathComponent("codex_usage.py").path
        let result: Set<String>? = await Task.detached {
            do {
                let data = try pythonOutput(script: URL(fileURLWithPath: script), arguments: ["--available-windows"])
                guard let values = try JSONSerialization.jsonObject(with: data) as? [String: Bool] else { return nil }
                return Set(values.compactMap { $0.value ? $0.key : nil })
            } catch { return nil }
        }.value
        guard !Task.isCancelled else { return }
        probingAvailability = false
        guard let result else { return }
        availabilityKnown = true
        availableWindows = result
        guard settingsLoaded, !result.isEmpty, !result.contains(draft.window) else { return }
        // The user may have picked a window while this probe was running.
        guard !windowPickedDuringProbe else { return }
        draft.useAvailableWindow(result)
        message = "所选额度暂无数据，已切换为\(quotaLabel(draft.window))；请保存"
    }

    func refresh() {
        notifyMenuBar(refresh: true)
        message = "已请求查询最新额度；查询结果将在菜单中更新"
    }

    private func notifyMenuBar(refresh: Bool = false) {
        DistributedNotificationCenter.default().post(name: Notification.Name("local.codexusage.settingsChanged"),
                                                     object: nil, userInfo: refresh ? ["refresh": true] : nil)
    }

    func save() {
        guard settingsLoaded, !busy, draft != saved else { return }
        let proposed = draft
        let changes: Data
        do {
            changes = try proposed.changes(from: saved)
        } catch {
            message = "无法保存设置，请重新打开设置窗口。"
            failed = true
            return
        }
        let script = support.appendingPathComponent("codex_usage.py").path
        busy = true
        message = "正在应用…"
        failed = false
        Task {
            let errorText: String? = await Task.detached {
                do {
                    let process = Process()
                    let input = Pipe(), errors = Pipe()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                    process.arguments = [script, "--save-settings"]
                    process.standardInput = input
                    process.standardOutput = FileHandle.nullDevice
                    process.standardError = errors
                    try process.run()
                    input.fileHandleForWriting.write(changes)
                    try input.fileHandleForWriting.close()
                    let errorData = errors.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    if process.terminationStatus != 0 {
                        let detail = String(data: errorData, encoding: .utf8) ?? ""
                        return "保存失败，请检查设置目录是否可写。\n" + String(detail.suffix(240))
                    }
                    return nil
                } catch { return "保存失败：\(error.localizedDescription)" }
            }.value
            busy = false
            if let errorText {
                message = errorText
                failed = true
            } else {
                saved = proposed
                notifyMenuBar()
                message = "已应用 · 每 \(proposed.refresh_minutes) 分钟刷新"
            }
        }
    }
}

struct SettingsView: View {
    @StateObject private var store = SettingsStore()
    @StateObject private var deepSeek = DeepSeekStore()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var hasEdits: Bool { store.draft != store.saved }
    private var source: SettingsSource? { SettingsSource(rawValue: store.selectedTab) }
    private var title: String {
        switch store.selectedTab {
        case "appearance": return "菜单栏外观"
        case "general": return "通用"
        default: return source?.rawValue ?? "数据源"
        }
    }
    private var valueWeight: Font.Weight {
        store.draft.weight == "semibold" ? .semibold : store.draft.weight == "medium" ? .medium : .regular
    }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("数据源").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    addSourceControl
                }
                .frame(height: 32)
                .padding(.leading, 18).padding(.trailing, 10)
                .padding(.top, 10)

                List(selection: Binding<String?>(
                    get: { store.selectedTab },
                    set: { if let page = $0 { store.selectedTab = page } }
                )) {
                    ForEach(store.sources, id: \.self) { item in
                        sidebarRow(item.rawValue, icon: item.icon, page: item.rawValue)
                    }
                    Section("偏好设置") {
                        sidebarRow("通用", icon: "slider.horizontal.3", page: "general")
                        sidebarRow("菜单栏外观", icon: "menubar.rectangle", page: "appearance")
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)

                Button { store.restoreDefaults() } label: { Label("恢复默认", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .padding(16)
            }
            .frame(width: 160)
            .background(.regularMaterial)

            Divider()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.title2.weight(.semibold))
                        if let source { Text(source.subtitle).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if let source, store.sources.count > 1 {
                        Button {
                            store.draft[keyPath: source.visibility] = false
                            store.selectVisiblePage()
                        } label: { Image(systemName: "minus.circle").frame(width: 26, height: 26) }
                        .buttonStyle(.borderless).foregroundStyle(.secondary)
                        .accessibilityLabel("移除数据源").help("移除 " + source.rawValue)
                    }
                }
                .padding(.horizontal, 20).frame(height: 64)
                if source != nil {
                    Picker("设置分栏", selection: $store.sourcePane) {
                        ForEach(SourcePane.allCases, id: \.self) { pane in
                            Text(pane.rawValue).tag(pane)
                        }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .padding(.horizontal, 20).padding(.bottom, 4)
                }
                detail
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .id(store.selectedTab + store.sourcePane.rawValue)
                    .transition(reduceMotion ? .identity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 4)), removal: .identity))
                    .clipped()
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: store.selectedTab + store.sourcePane.rawValue)

                if hasEdits || !store.message.isEmpty {
                    Divider()
                    HStack(spacing: 10) {
                        Text(store.message.isEmpty ? "有未保存的更改" : store.message)
                            .font(.caption)
                            .foregroundStyle(store.failed ? Color.red : Color.secondary)
                        Spacer(minLength: 0)
                        if hasEdits {
                            Button("撤销更改") { store.draft = store.saved }
                            Button("保存并应用") { store.save() }
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut("s", modifiers: .command)
                        }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 10)
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .disabled(store.busy || !store.settingsLoaded)
        .frame(minWidth: 590, idealWidth: 640, maxWidth: 900, minHeight: 370, idealHeight: 500, maxHeight: 850)
        .task(id: store.selectedTab) {
            if source == .codex { await store.refreshAvailability() }
        }
        .onChange(of: store.sources) { _ in store.selectVisiblePage() }
    }

    private func sidebarRow(_ label: String, icon: String, page: String) -> some View {
        Label(label, systemImage: icon)
            .frame(maxWidth: .infinity, minHeight: 31, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(store.hoveredPage == page && store.selectedTab != page ? 0.055 : 0))
                    .padding(.horizontal, -5)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: store.hoveredPage)
            }
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { store.hoveredPage = page }
                else if store.hoveredPage == page { store.hoveredPage = nil }
            }
            .tag(page)
    }

    private func addSource(_ item: SettingsSource) {
        store.draft[keyPath: item.visibility] = true
        store.selectedTab = item.rawValue
    }

    private var addSourceControl: some View {
        Menu {
            ForEach(SettingsSource.allCases, id: \.self) { item in
                let added = store.draft[keyPath: item.visibility]
                Button { addSource(item) } label: {
                    Label(added ? "\(item.rawValue)（已添加）" : item.rawValue,
                          systemImage: added ? "checkmark" : item.icon)
                }
                .disabled(added)
            }
        } label: { addIcon }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("添加数据源").help("添加数据源")
    }

    private var addIcon: some View {
        Image(systemName: "plus.circle").frame(width: 26, height: 26).contentShape(Rectangle())
    }

    @ViewBuilder private var detail: some View {
        if let source {
            Form {
                if store.sourcePane == .account {
                    switch source {
                    case .codex:
                        Section("账户") {
                            LabeledContent("可用额度窗口", value: availableQuotaText)
                            Link("打开 Codex 官方用量页面", destination: URL(string: "https://chatgpt.com/codex/settings/usage")!)
                        }
                    case .openCode:
                        Section("OpenCode CLI") {
                            TextField("CLI 路径", text: $store.draft.opencode_cli, prompt: Text("留空自动探测"))
                            Text("自动查找 PATH、nvm、Homebrew 等位置的 opencode。")
                                .font(.caption).foregroundStyle(.secondary)
                            Link("打开 OpenCode 控制台", destination: URL(string: "https://opencode.ai/console")!)
                        }
                    case .claude: ClaudeAccountSettings(display: store.draft.claude_display)
                    case .deepSeek:
                        DeepSeekAccountSettings(store: deepSeek)
                            .onAppear { deepSeek.refresh(enabled: true) }
                            .onDisappear { deepSeek.refresh(enabled: false) }
                    }
                } else {
                    switch source {
                    case .codex: codexDisplaySettings
                    case .openCode: openCodeDisplaySettings
                    case .claude:
                        Section("弹窗显示") { PercentagePicker(display: $store.draft.claude_display) }
                    case .deepSeek:
                        Section("弹窗显示") { Toggle("显示充值与赠送明细", isOn: $store.draft.deepseek_show_breakdown) }
                    }
                }
            }.formStyle(.grouped)
        } else if store.selectedTab == "appearance" {
            appearanceSettings
        } else {
            generalSettings
        }
    }

    private var availableQuotaText: String {
        guard store.availabilityKnown else { return store.probingAvailability ? "正在读取…" : "暂未获取" }
        let labels = ["primary", "secondary"].filter(store.canSelect).map(store.quotaLabel)
        return labels.isEmpty ? "暂无可用窗口" : labels.joined(separator: "、")
    }

    private var menuPreview: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(store.draft.menu_bar_items) { id in
                    if let metric = store.catalog.first(where: { $0.id == id }) {
                        let reading = metric.reading(used: 18, display: store.draft.displayMode(for: metric))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(reading.label)
                                .font(.system(size: CGFloat(store.draft.label_size), weight: .light))
                            Text(reading.value)
                                .font(.system(size: CGFloat(store.draft.value_size), weight: valueWeight))
                                .offset(y: -CGFloat(store.draft.value_offset))
                        }
                        .frame(minWidth: CGFloat(store.draft.width), minHeight: 22)
                    }
                }
            }
            .foregroundStyle(.primary)
        }
        .frame(height: 22)
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .help("菜单栏示例；数字为示意数据")
    }

    @ViewBuilder private var codexDisplaySettings: some View {
        Section {
            Picker("当前主额度", selection: Binding(
                get: { store.draft.window },
                set: { selected in
                    if store.canSelect(selected) {
                        store.windowPickedDuringProbe = true
                        store.draft.window = selected
                    }
                }
            )) {
                ForEach(["primary", "secondary"], id: \.self) { key in
                    Text(store.quotaLabel(key) + (store.canSelect(key) ? "" : "（暂无数据）"))
                        .tag(key).disabled(!store.canSelect(key))
                }
            }
            if store.availabilityKnown && store.availableWindows.isEmpty {
                Text("当前没有可用额度窗口").font(.caption).foregroundStyle(.secondary)
            }
            PercentagePicker(display: $store.draft.display)
            Toggle("显示每日用量", isOn: $store.draft.show_tokens)
            Toggle("显示重置倒计时", isOn: $store.draft.show_countdown)
        } header: { Text("弹窗显示") }
        Section {
            Toggle("菜单内低额度提示", isOn: $store.draft.low_quota_warning)
            if store.draft.low_quota_warning {
                Picker("剩余不超过", selection: $store.draft.low_quota_threshold) {
                    ForEach([10, 20, 30], id: \.self) { value in Text("\(value)%").tag(value) }
                }
            }
            Picker("额度记录过时提醒", selection: $store.draft.stale_minutes) {
                ForEach([15, 30, 60, 120], id: \.self) { minute in Text("超过 \(minute) 分钟").tag(minute) }
            }
            Text("过时提醒适用于所有菜单栏额度指标。")
                .font(.caption).foregroundStyle(.secondary)
        } header: { Text("提醒") }
    }

    @ViewBuilder private var openCodeDisplaySettings: some View {
        Section {
            PercentagePicker(display: $store.draft.opencode_display)
        } header: { Text("弹窗显示") }
        Section {
            Toggle("在弹层显示 Go 额度", isOn: $store.draft.opencode_show_go)
            Toggle(store.quotaLabel("rolling"), isOn: $store.draft.opencode_show_rolling)
                .disabled(!store.draft.opencode_show_go)
            Toggle(store.quotaLabel("weekly"), isOn: $store.draft.opencode_show_weekly)
                .disabled(!store.draft.opencode_show_go)
            Toggle(store.quotaLabel("monthly"), isOn: $store.draft.opencode_show_monthly)
                .disabled(!store.draft.opencode_show_go)
            Text("登录 OpenCode 后可查看 Go 额度。")
                .font(.caption).foregroundStyle(.secondary)
        } header: { Text("Go 额度") }
        Section {
            Toggle("显示本地统计", isOn: $store.draft.opencode_show_stats)
            if store.draft.opencode_show_stats {
                Picker("统计范围", selection: $store.draft.opencode_days) {
                    Text("近 7 日").tag(7)
                    Text("近 30 日").tag(30)
                }.pickerStyle(.segmented)
                Toggle("详情中显示费用", isOn: $store.draft.opencode_show_cost)
            }
        } header: { Text("本地统计") }
    }

    private func menuBarSelection(_ metric: MenuBarMetric) -> Binding<Bool> {
        Binding(
            get: { store.draft.menu_bar_items.contains(metric.id) },
            set: { enabled in
                store.draft.menu_bar_items = MenuBarMetric.selection(store.draft.menu_bar_items,
                                                                     metric: metric, enabled: enabled, catalog: store.catalog)
            }
        )
    }

    private var generalSettings: some View {
        Form {
            Section {
                Picker("刷新间隔", selection: $store.draft.refresh_minutes) {
                    ForEach([1, 2, 5, 10, 15, 30], id: \.self) { minute in
                        Text("每 \(minute) 分钟" + (minute == 5 ? "（默认）" : "")).tag(minute)
                    }
                }
                Text("DeepSeek 余额跟随刷新间隔更新。各服务独立查询。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("立即查询额度") { store.refresh() }
                    Spacer()
                    Link("打开 Codex 官方用量页面", destination: URL(string: "https://chatgpt.com/codex/settings/usage")!)
                }
            } header: { Text("刷新") }
        }.formStyle(.grouped)
    }

    private var appearanceSettings: some View {
        Form {
            Section { menuPreview } header: { Text("菜单栏预览") }
            Section {
                HStack {
                    Button("全部显示") { store.draft.menu_bar_items = store.catalog.filter { !$0.automatic }.map(\.id) }
                    Button("仅 Codex 主额度") { store.draft.menu_bar_items = store.catalog.filter { $0.provider == "codex" && $0.automatic }.map(\.id) }
                }
                ForEach(store.catalog) { metric in
                    Toggle(metric.label, isOn: menuBarSelection(metric))
                        .disabled(store.draft.menu_bar_items == [metric.id])
                }
                Text("至少保留一项。菜单栏指标独立于弹窗的数据源列表。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("菜单栏显示内容") }
                Section {
                    Stepper("标签字号：\(store.draft.label_size) pt", value: $store.draft.label_size, in: 6...10)
                    Stepper("数字字号：\(store.draft.value_size) pt", value: $store.draft.value_size, in: 10...15)
                    Picker("数字字重", selection: $store.draft.weight) {
                        Text("常规 Regular").tag("regular")
                        Text("中等 Medium").tag("medium")
                        Text("半粗 Semibold").tag("semibold")
                    }
                    Stepper("组件宽度：\(store.draft.width) pt", value: $store.draft.width, in: 30...44)
                    Stepper("数字向上偏移：\(store.draft.value_offset) pt", value: $store.draft.value_offset, in: -2...2)
                } header: { Text("菜单栏外观") }
        }.formStyle(.grouped)
    }
}

private struct PercentagePicker: View {
    @Binding var display: String
    var body: some View {
        Picker("数字含义", selection: $display) {
            Text("剩余百分比").tag("remaining")
            Text("已用百分比").tag("used")
        }.pickerStyle(.segmented)
    }
}

private struct ClaudeAccountSettings: View {
    let display: String
    @StateObject private var connection = Connection()

    @MainActor private final class Connection: ObservableObject {
        @Published var report: ClaudeReport?
        @Published var busy = false

        func update(_ action: String) async {
            guard !busy else { return }
            busy = true
            report = await ClaudeReport.load(action)
            busy = false
        }
    }

    var body: some View {
        Section("Claude Code") {
            HStack {
                Text("状态栏同步")
                Spacer()
                if connection.busy {
                    ProgressView().controlSize(.small)
                } else if let report = connection.report {
                    if report.error == nil {
                        Text(report.connected ? "已连接" : "未连接").foregroundStyle(.secondary)
                    }
                    Button(report.error != nil ? "重试" : report.connected ? "断开" : "连接") {
                        Task { await connection.update(report.error != nil ? "read" : report.connected ? "disconnect" : "connect") }
                    }
                }
            }
            if let error = connection.report?.error {
                Text(error).foregroundStyle(.orange)
            } else if let report = connection.report, report.connected {
                if report.windows.isEmpty {
                    Text(report.statusText).font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(report.windows) { window in
                        LabeledContent(window.label, value: (display == "used" ? "已用 " : "剩余 ")
                                       + "\(Int(window.amount(display: display).rounded()))%")
                    }
                }
            } else {
                Text("连接后，Claude Code 会在订阅会话中同步 5 小时和每周额度。已有状态栏会继续显示。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Link("打开 Claude 官方用量页面", destination: URL(string: "https://claude.ai/settings/usage")!)
        }
        .task { await connection.update("read") }
    }
}

private struct DeepSeekAccountSettings: View {
    @ObservedObject var store: DeepSeekStore
    @StateObject private var editor = DeepSeekKeyEditor()

    var body: some View {
        Section("账户") {
            HStack {
                Text("API 密钥")
                Spacer()
                if !editor.editing && (!store.loading || store.configured) {
                    Text(store.configured ? "已配置" : "未配置").foregroundStyle(.secondary)
                }
                Button(editor.editing ? "取消" : store.configured ? "更换密钥" : "添加密钥") {
                    if editor.editing { editor.close() } else { editor.editing = true }
                }
                .disabled(store.loading && !store.configured && !editor.editing)
            }
            if editor.editing {
                DeepSeekKeyForm(store: store, editor: editor).padding(.vertical, 3)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("账户余额").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    if let date = store.updatedAt {
                        Text(date, style: .time).font(.caption).foregroundStyle(.tertiary)
                            .help("上次成功查询的时间")
                    }
                    if store.loading {
                        ProgressView().controlSize(.small).accessibilityLabel("正在查询余额")
                    } else if store.configured {
                        Button { store.refresh(enabled: true) } label: {
                            Label("刷新余额", systemImage: "arrow.clockwise")
                        }.buttonStyle(.borderless)
                    }
                }
                if let rows = store.balance?.balanceInfos, !rows.isEmpty {
                    UsageCountUp(animate: true) { progress in
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(rows.indices, id: \.self) { index in
                                let row = rows[index]
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(DeepSeekBalance.amount(row.totalBalance, progress: progress))
                                        .font(.system(size: 29, weight: .semibold, design: .rounded))
                                        .monospacedDigit().accessibilityLabel(row.totalBalance)
                                    Text(row.currency).foregroundStyle(.secondary)
                                }
                                Text("充值 \(row.toppedUpBalance)　·　赠送 \(row.grantedBalance)")
                                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }.id(store.balanceRevision)
                } else if !store.loading && store.message == nil {
                    Text(store.configured ? "接口未返回余额明细" : "添加 API 密钥后可查询余额")
                        .foregroundStyle(.secondary)
                }
                if store.balance?.isAvailable == false {
                    Text("余额不足，API 调用不可用").foregroundStyle(.orange)
                }
                if let message = store.message { Text(message).foregroundStyle(.orange) }
            }
            .padding(.vertical, 4)
        }
    }
}

@main struct CodexUsageSettingsApp: App {
    var body: some Scene {
        Window("用量设置", id: "settings") {
            SettingsView().onAppear {
                NSApp.activate(ignoringOtherApps: true)
                #if DEBUG
                if CommandLine.arguments.contains("--preview") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        if let view = NSApp.keyWindow?.contentView,
                           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                            view.cacheDisplay(in: view.bounds, to: rep)
                            let image = NSImage(size: view.bounds.size)
                            image.lockFocus()
                            NSColor.windowBackgroundColor.setFill()
                            NSRect(origin: .zero, size: image.size).fill()
                            rep.draw(in: NSRect(origin: .zero, size: image.size))
                            image.unlockFocus()
                            if let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) {
                                try? bitmap.representation(using: .png, properties: [:])?
                                    .write(to: URL(fileURLWithPath: "/tmp/codex-settings.png"))
                            }
                        }
                        NSApp.terminate(nil)
                    }
                }
                #endif
            }
        }.defaultSize(width: 640, height: 500)
        .windowResizability(.contentSize)
    }
}
