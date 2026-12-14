import SwiftUI
import AppKit

enum SettingsSource: String, CaseIterable {
    case codex = "Codex", openCode = "OpenCode", deepSeek = "DeepSeek", claude = "Claude", antigravity = "Antigravity"
    var id: String { rawValue.lowercased() }
    var icon: String {
        switch self {
        case .codex: return "terminal"
        case .openCode: return "curlybraces"
        case .deepSeek: return "creditcard"
        case .claude: return "sparkle"
        case .antigravity: return "sparkles"
        }
    }
    var visibility: WritableKeyPath<Preferences, Bool> {
        switch self {
        case .codex: return \.show_codex
        case .openCode: return \.show_opencode
        case .deepSeek: return \.show_deepseek
        case .claude: return \.show_claude
        case .antigravity: return \.show_antigravity
        }
    }
}

@MainActor final class SettingsStore: ObservableObject {
    @Published var selectedTab: String {
        didSet {
            if rememberSelection { UserDefaults.standard.set(selectedTab, forKey: "settingsPage") }
        }
    }
    @Published var catalog: [MenuBarMetric] = []
    @Published var draft = Preferences() {
        didSet {
            guard settingsLoaded, !syncingSkip else { return }
            var normalized = draft
            normalized.syncSharedSettings()
            if draft != normalized { draft = normalized }
            guard draft != oldValue else { return }
            failed = false
            message = ""
            scheduleSave()
        }
    }
    @Published private(set) var saved = Preferences()
    @Published private(set) var busy = false
    @Published private(set) var settingsLoaded = false
    @Published private(set) var availableWindows: Set<String> = ["primary", "secondary"]
    @Published private(set) var probingAvailability = false
    @Published private(set) var availabilityKnown = false
    @Published var message = ""
    @Published var failed = false
    var windowPickedDuringProbe = false
    var hasEdits: Bool { draft != saved }
    private let rememberSelection: Bool
    private let delay: UInt64
    private let persist: @Sendable (Data) async throws -> Void
    private let notify: () -> Void
    private var syncingSkip = false
    private var debounce: Task<Void, Never>?
    private var saving: Task<Void, Never>?

    init(payload: SettingsPayload? = nil, rememberSelection: Bool = true,
         delay: UInt64 = 300_000_000,
         persist: (@Sendable (Data) async throws -> Void)? = nil,
         notify: (() -> Void)? = nil) {
        self.rememberSelection = rememberSelection
        self.delay = delay
        self.persist = persist ?? { data in
            try await Task.detached {
                _ = try pythonOutput(script: SettingsPayload.script, arguments: ["--save-settings"], input: data)
            }.value
        }
        self.notify = notify ?? {
            DistributedNotificationCenter.default().post(name: Notification.Name("local.codexusage.settingsChanged"), object: nil)
        }
        selectedTab = CommandLine.arguments.contains("--appearance") ? "appearance"
            : rememberSelection ? UserDefaults.standard.string(forKey: "settingsPage") ?? "general" : "general"
        if let payload { applyInitial(payload) }
        else { loadInitial() }
    }

    func loadInitial() {
        guard !settingsLoaded else { return }
        failed = false
        message = ""
        Task {
            let initial = await Task.detached { try? SettingsPayload.load() }.value
            guard let initial else {
                message = "无法读取设置，请检查本机安装。"
                failed = true
                return
            }
            applyInitial(initial)
        }
    }

    private func applyInitial(_ initial: SettingsPayload) {
        draft = initial.settings
        draft.syncSharedSettings()
        catalog = initial.metrics
        saved = draft
        selectVisiblePage()
        settingsLoaded = true
    }

    var sources: [SettingsSource] {
        draft.enabled_sources.compactMap { id in SettingsSource.allCases.first { $0.id == id } }
    }
    var visibleCardCount: Int { sources.filter { draft[keyPath: $0.visibility] }.count }
    func selectVisiblePage() {
        if !["general", "appearance", "about"].contains(selectedTab) && !sources.contains(where: { $0.rawValue == selectedTab }) {
            selectedTab = "general"
        }
    }

    func addSource(_ source: SettingsSource) {
        guard !sources.contains(source) else { return }
        var next = draft
        next.enabled_sources.append(source.id)
        next[keyPath: source.visibility] = true
        draft = next
        selectedTab = source.rawValue
    }
    func removalReason(_ source: SettingsSource) -> String? {
        if draft[keyPath: source.visibility] && visibleCardCount == 1 { return "请先显示另一张弹窗卡片" }
        if draft.menu_bar_items.allSatisfy({ $0.provider == source.id }) { return "请先添加其他来源的菜单栏项目" }
        return nil
    }
    func removeSource(_ source: SettingsSource) {
        guard removalReason(source) == nil else { return }
        var next = draft
        next.enabled_sources.removeAll { $0 == source.id }
        next[keyPath: source.visibility] = false
        next.menu_bar_items.removeAll { $0.provider == source.id }
        draft = next
        selectVisiblePage()
    }
    func selectMetric(_ metric: MenuBarMetric, enabled: Bool) {
        guard draft.enabled_sources.contains(metric.provider) else { return }
        draft.menu_bar_items = MenuBarMetric.selection(draft.menu_bar_items, metric: metric, enabled: enabled, catalog: catalog)
    }
    func moveMetric(_ id: MetricID, by distance: Int) {
        guard let index = draft.menu_bar_items.firstIndex(of: id),
              draft.menu_bar_items.indices.contains(index + distance) else { return }
        var items = draft.menu_bar_items
        items.swapAt(index, index + distance)
        draft.menu_bar_items = items
    }
    func moveMetric(_ id: MetricID, to target: MetricID) {
        guard id != target, draft.menu_bar_items.contains(id), draft.menu_bar_items.contains(target) else { return }
        var items = draft.menu_bar_items
        let targetIndex = items.firstIndex(of: target)!
        items.removeAll { $0 == id }
        items.insert(id, at: targetIndex)
        draft.menu_bar_items = items
    }
    func restoreDefaults(appearance: Bool) {
        // Swift and Python defaults are checked for parity by test_settings.
        applyDefaults(Preferences(), appearance: appearance)
    }
    func applyDefaults(_ defaults: Preferences, appearance: Bool) {
        var next = draft
        if appearance {
            next.label_size = defaults.label_size; next.value_size = defaults.value_size
            next.weight = defaults.weight; next.width = defaults.width; next.value_offset = defaults.value_offset
        } else {
            next.refresh_minutes = defaults.refresh_minutes; next.display = defaults.display
            next.show_tokens = defaults.show_tokens; next.show_countdown = defaults.show_countdown
            next.stale_minutes = defaults.stale_minutes; next.low_quota_warning = defaults.low_quota_warning
            next.low_quota_threshold = defaults.low_quota_threshold
        }
        draft = next
    }
    func quotaLabel(_ key: String) -> String { catalog.first { $0.meter == key }?.quotaLabel ?? "额度" }
    func canSelect(_ key: String) -> Bool { availableWindows.contains(key) }
    func refreshAvailability() async {
        probingAvailability = true
        let result: Set<String>? = await Task.detached {
            guard let data = try? pythonOutput(script: SettingsPayload.script, arguments: ["--available-windows"]),
                  let values = try? JSONDecoder().decode([String: Bool].self, from: data) else { return nil }
            return Set(values.compactMap { $0.value ? $0.key : nil })
        }.value
        probingAvailability = false
        guard !Task.isCancelled, let result else { return }
        availableWindows = result
        availabilityKnown = true
        // Availability is informational; opening a page must never rewrite a preference.
    }
    func applyExternalSkip(_ version: String) {
        guard settingsLoaded, draft.skipped_version == saved.skipped_version else { return }
        syncingSkip = true
        saved.skipped_version = version
        draft.skipped_version = version
        syncingSkip = false
    }

    func refresh() {
        DistributedNotificationCenter.default().post(name: Notification.Name("local.codexusage.settingsChanged"),
                                                     object: nil, userInfo: ["refresh": true])
        message = "已请求刷新，结果将在菜单栏更新。"
    }
    private func scheduleSave() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            guard let self else { return }
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            save()
        }
    }
    func save() {
        debounce?.cancel()
        guard settingsLoaded, !busy, hasEdits else { return }
        let proposed = draft
        let writesSkip = proposed.skipped_version != saved.skipped_version
        guard let changes = try? proposed.changes(from: saved) else {
            failed = true; message = "无法保存设置，请重试。"; return
        }
        busy = true
        failed = false
        saving = Task {
            do {
                try await persist(changes)
                var committed = proposed
                if !writesSkip { committed.skipped_version = saved.skipped_version }
                saved = committed
                busy = false
                notify()
                message = ""
                if hasEdits { save() }
            } catch {
                busy = false
                failed = true
                message = "未能保存更改，请检查设置目录是否可写后重试。"
            }
        }
    }
    func flush() async -> Bool {
        debounce?.cancel()
        if !busy { save() }
        while busy {
            await saving?.value
        }
        return !hasEdits
    }
    func discardPending() {
        debounce?.cancel()
        draft = saved
        debounce?.cancel()
        failed = false
        message = ""
    }
}
