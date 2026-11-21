import SwiftUI
import AppKit

enum SettingsSource: String, CaseIterable {
    case codex = "Codex", openCode = "OpenCode", deepSeek = "DeepSeek"

    var icon: String {
        switch self {
        case .codex: return "terminal"
        case .openCode: return "curlybraces"
        case .deepSeek: return "creditcard"
        }
    }

    var subtitle: String {
        switch self {
        case .codex: return "账户额度与每日用量"
        case .openCode: return "Go 额度与本机统计"
        case .deepSeek: return "官方账户余额"
        }
    }

    var visibility: WritableKeyPath<Preferences, Bool> {
        switch self {
        case .codex: return \.show_codex
        case .openCode: return \.show_opencode
        case .deepSeek: return \.show_deepseek
        }
    }
}

@MainActor final class SettingsStore: ObservableObject {
    @Published var selectedTab = CommandLine.arguments.contains("--appearance") ? "appearance" : "sources"
    @Published var catalog: [MenuBarMetric] = []
    @Published var draft = Preferences()
    @Published var saved = Preferences()
    @Published var busy = false
    @Published private(set) var availableWindows: Set<String> = ["primary", "secondary"]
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
        let script = support.appendingPathComponent("codex_usage.py").path
        let result: Set<String>? = await Task.detached {
            do {
                let data = try pythonOutput(script: URL(fileURLWithPath: script), arguments: ["--available-windows"])
                guard let values = try JSONSerialization.jsonObject(with: data) as? [String: Bool] else { return nil }
                return Set(values.compactMap { $0.value ? $0.key : nil })
            } catch { return nil }
        }.value
        guard !Task.isCancelled, let result else { return }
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
        guard settingsLoaded else { return }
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
    private var sources: [SettingsSource] { SettingsSource.allCases.filter { store.draft[keyPath: $0.visibility] } }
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
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if store.selectedTab != "sources" {
                    Button { store.selectedTab = "sources" } label: {
                        Image(systemName: "chevron.backward").frame(width: 24, height: 26)
                    }
                    .buttonStyle(.plain).accessibilityLabel("返回数据源")
                }
                Text(title).font(.system(size: 20, weight: .semibold))
                Spacer()
                if store.selectedTab == "sources" {
                    Menu {
                        ForEach(SettingsSource.allCases, id: \.self) { item in
                            let added = sources.contains(item)
                            Button {
                                store.draft[keyPath: item.visibility] = true
                                store.selectedTab = item.rawValue
                            } label: {
                                Label(added ? "\(item.rawValue)（已添加）" : item.rawValue,
                                      systemImage: added ? "checkmark" : item.icon)
                            }
                            .disabled(added)
                        }
                    } label: { Image(systemName: "plus").frame(width: 25, height: 25) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .fixedSize().background(Circle().fill(Color.primary.opacity(0.065)))
                    .accessibilityLabel("添加数据源").help("添加数据源")
                } else if let source {
                    Button("移除数据源") {
                        store.draft[keyPath: source.visibility] = false
                        store.selectedTab = "sources"
                    }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                    .disabled(sources.count <= 1).help(sources.count <= 1 ? "至少保留一个数据源" : "从菜单弹窗移除")
                }
            }
            .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 16)
            .disabled(store.busy || !store.settingsLoaded)

            Group {
                switch store.selectedTab {
                case SettingsSource.codex.rawValue: codexSettings.task { await store.refreshAvailability() }
                case SettingsSource.openCode.rawValue: openCodeSettings
                case SettingsSource.deepSeek.rawValue:
                    VStack {
                        DeepSeekCard(store: deepSeek) { Text($0).font(.headline) }
                            .padding(.horizontal, 24)
                        Spacer()
                    }
                    .onAppear { deepSeek.refresh(enabled: true) }
                    .onDisappear { deepSeek.refresh(enabled: false) }
                case "general": generalSettings
                case "appearance": appearanceSettings
                default: sourceList
                }
            }
            .scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .id(store.selectedTab)
            .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 5)))
            .disabled(store.busy || !store.settingsLoaded)
            Divider()
            VStack(spacing: 8) {
                if !store.message.isEmpty {
                    Text(store.message).font(.caption).foregroundStyle(store.failed ? Color.red : Color.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("恢复默认") { store.restoreDefaults(); store.selectedTab = "sources" }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                    Spacer()
                    Button("撤销更改") { store.draft = store.saved; store.selectedTab = "sources" }
                        .disabled(store.draft == store.saved)
                    Button("保存并应用") { store.save() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(store.draft == store.saved)
                }
            }
            .controlSize(.small).padding(.horizontal, 22).padding(.vertical, 14)
            .disabled(store.busy || !store.settingsLoaded)
        }
        .frame(width: 452, height: 470)
        .background(.regularMaterial)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: store.selectedTab)
        .onChange(of: store.draft) { _ in store.message = ""; store.failed = false }
    }

    private var sourceList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(sources, id: \.self) { item in
                    navigationRow(item.rawValue, icon: item.icon, subtitle: item.subtitle, page: item.rawValue)
                    if item != sources.last { Divider().padding(.leading, 48) }
                }
                Divider().padding(.vertical, 12)
                navigationRow("通用", icon: "slider.horizontal.3", page: "general")
                navigationRow("菜单栏外观", icon: "menubar.rectangle", page: "appearance")
            }.padding(.horizontal, 20)
        }
    }

    private func navigationRow(_ name: String, icon: String, subtitle: String? = nil, page: String) -> some View {
        Button { store.selectedTab = page } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.055)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.system(size: 13, weight: .medium))
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 4).padding(.vertical, subtitle == nil ? 6 : 10)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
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

    private var codexSettings: some View {
        Form {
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
                Picker("数字含义", selection: $store.draft.display) {
                    Text("剩余百分比").tag("remaining")
                    Text("已用百分比").tag("used")
                }
                Toggle("显示每日用量", isOn: $store.draft.show_tokens)
                Toggle("显示重置倒计时", isOn: $store.draft.show_countdown)
            } header: { Text("用量显示") }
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
                Text("低额度提示检查两个窗口，仅在数据未过时时显示；过时阈值同时用于 Codex 和 OpenCode 菜单栏指标。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("提醒") }
        }.formStyle(.grouped)
    }

    private var openCodeSettings: some View {
        Form {
            Section {
                Picker("数字含义", selection: $store.draft.opencode_display) {
                    Text("剩余百分比").tag("remaining")
                    Text("已用百分比").tag("used")
                }
            } header: { Text("额度显示") }
            Section {
                Toggle("在弹层显示 Go 额度", isOn: $store.draft.opencode_show_go)
                Toggle(store.quotaLabel("rolling"), isOn: $store.draft.opencode_show_rolling)
                    .disabled(!store.draft.opencode_show_go)
                Toggle(store.quotaLabel("weekly"), isOn: $store.draft.opencode_show_weekly)
                    .disabled(!store.draft.opencode_show_go)
                Toggle(store.quotaLabel("monthly"), isOn: $store.draft.opencode_show_monthly)
                    .disabled(!store.draft.opencode_show_go)
                Text("仅影响弹层；菜单栏显示项在“外观”中单独设置。Go 额度需要 OpenCode 已登录。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Go 额度") }
            Section {
                Toggle("显示本地统计", isOn: $store.draft.opencode_show_stats)
                if store.draft.opencode_show_stats {
                    Picker("统计范围", selection: $store.draft.opencode_days) {
                        Text("近 7 日").tag(7)
                        Text("近 30 日").tag(30)
                    }
                    Toggle("详情中显示费用", isOn: $store.draft.opencode_show_cost)
                }
            } header: { Text("本地统计") }
            Section {
                TextField("CLI 路径", text: $store.draft.opencode_cli, prompt: Text("留空自动探测"))
                Text("自动查找 PATH、nvm、Homebrew 等位置的 opencode。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("OpenCode CLI") }
        }.formStyle(.grouped)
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
        }.windowResizability(.contentSize)
    }
}
