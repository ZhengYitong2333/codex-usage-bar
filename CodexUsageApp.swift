import AppKit
import SwiftUI
import OSLog

// MARK: - Model returned by codex_usage.py --ui-json

struct UIModel: Codable, Equatable {
    struct Headline: Codable, Equatable {
        var label: String
        var mode: String
        var amount: Double
        var used: Double
        var remaining: Double
    }

    struct Window: Codable, Equatable, Identifiable {
        var key: String
        var label: String
        var available: Bool
        var used: Double?
        var remaining: Double?
        var amount: Double?
        var status: String?
        var reason: String?
        var resetText: String?
        var resetAt: String?
        var resetsAt: Double?
        var id: String { key }
    }

    struct Tokens: Codable, Equatable {
        var text: String
        var raw: Int?
        var label: String?
    }

    struct Day: Codable, Equatable, Identifiable {
        var date: String
        var tokens: Int
        var inputTokens: Int?
        var outputTokens: Int?
        var text: String
        var available: Bool?
        var id: String { date }
    }

    typealias Icon = MenuBarStyle

    var tooltip: String
    /// The ChatGPT plan behind the quota, e.g. "pro"; absent for log-only data.
    var plan: String?
    var iconValue: String
    var stale: Bool
    var displayedKey: String?
    var headline: Headline?
    var windows: [Window]
    var detailWindows: [Window] {
        windows.filter { window in
            (window.available || window.status == "待更新") &&
            (headline == nil || window.key != displayedKey)
        }
    }
    func popupWindows(_ prefs: Preferences) -> [Window] {
        guard prefs.codex_show_quota else { return [] }
        return windows.filter {
            ($0.key == "primary" ? prefs.codex_show_primary : prefs.codex_show_secondary)
                && ($0.available || $0.status == "待更新")
        }
    }

    var lowQuota: [String]
    var tokens: Tokens?
    var history: [Day]
    var tokensSource: String?
    var tokensNote: String?
    var tokensLabel: String?
    var updated: String
    var error: String?
    var authRequired: Bool?
    var source: String
    var mode: String
    var showCodex: Bool
    var showOpenCode: Bool
    var icon: Icon?
    var metrics: [MenuBarMetric]?
    var quotaUpdated: Double?

    mutating func applyPreferences(_ prefs: Preferences) {
        mode = prefs.display == "used" ? "已用" : "剩余"
        if let quotaUpdated { stale = Date().timeIntervalSince1970 - quotaUpdated > Double(prefs.stale_minutes * 60) }
        for index in windows.indices {
            if let used = windows[index].used {
                windows[index].amount = prefs.display == "used" ? used : 100 - used
            }
            if let reset = windows[index].resetsAt {
                windows[index].resetText = quotaResetText(reset, countdown: prefs.show_countdown)
            }
        }
        let chosen = windows.first { $0.key == prefs.window && $0.available }
            ?? windows.first { $0.available }
        if let chosen, let used = chosen.used {
            displayedKey = chosen.key
            headline = Headline(label: chosen.label, mode: mode, amount: prefs.display == "used" ? used : 100 - used,
                                used: used, remaining: 100 - used)
        }
        if var readings = metrics {
            for index in readings.indices {
                readings[index].display = prefs.display
                if readings[index].automatic {
                    readings[index].used = headline?.used
                    if let headline { readings[index].label = "Codex · " + headline.label }
                }
            }
            metrics = readings
        }
        lowQuota = windows.filter {
            $0.available && quotaIsLow(used: $0.used, updated: quotaUpdated, reset: $0.resetsAt, preferences: prefs)
        }.map(\.label)
    }
}

struct OpenCodeModel: Codable, Equatable {
    struct Meter: Codable, Equatable, Identifiable {
        var key: String
        var label: String
        var used: Double
        var remaining: Double
        var amount: Double
        var limited: Bool
        var resetsAt: Double?
        var resetText: String?
        var resetClock: String?
        var id: String { key }
    }

    struct Budget: Codable, Equatable, Identifiable {
        var label: String
        var limit: Double
        var spent: Double
        var remaining: Double
        var percent: Double
        var resetsAt: Double?
        var resetText: String?
        var id: String { label }
    }

    struct Tokens: Codable, Equatable {
        var input: Int
        var output: Int
        var reasoning: Int
        var cacheRead: Int
        var cacheWrite: Int
    }

    struct Activity: Codable, Equatable, Identifiable {
        var date: String
        var steps: Int
        var level: Int
        var id: String { date }
    }

    struct ModelUsage: Codable, Equatable, Identifiable {
        var id: String
        var provider: String?
        var tokens: Int
        var cost: Double?
        var share: Double?
    }

    struct Stats: Codable, Equatable {
        var tokens: Tokens
        var total: Int
        var totalText: String
        var inputText: String
        var outputText: String
        var cost: Double?
        var sessions: Int
        var activeDays: Int
        var streak: Int
        var activity: [Activity]
        var models: [ModelUsage]?
        var todayText: String?
        var history: [UIModel.Day]?
        var error: String?
    }

    var available: Bool
    var reason: String?
    var days: Int?
    var display: String?
    var workspace: String?
    var usageUrl: String?
    var goMeters: [Meter]?
    var menuBarMeters: [Meter]?
    var budgets: [Budget]?
    var showGo: Bool?
    var limitsStatus: String?
    var stats: Stats?
    var updated: Double?
    var error: String?
    var metrics: [MenuBarMetric]?

    mutating func applyPreferences(_ prefs: Preferences) {
        display = prefs.display
        if var meters = goMeters {
            for index in meters.indices {
                meters[index].amount = prefs.display == "used" ? meters[index].used : meters[index].remaining
                if let reset = meters[index].resetsAt {
                    meters[index].resetText = quotaResetText(reset, countdown: prefs.show_countdown)
                }
            }
            goMeters = meters
        }
        if var items = budgets {
            for index in items.indices {
                if let reset = items[index].resetsAt {
                    items[index].resetText = quotaResetText(reset, countdown: prefs.show_countdown)
                }
            }
            budgets = items
        }
    }
}

extension AntigravityModel {
    mutating func applyPreferences(_ prefs: Preferences) {
        display = prefs.display
        for groupIndex in groups.indices {
            for bucketIndex in groups[groupIndex].buckets.indices {
                let bucket = groups[groupIndex].buckets[bucketIndex]
                groups[groupIndex].buckets[bucketIndex].amount = prefs.display == "used" ? bucket.used : bucket.remaining
                if let reset = bucket.resetsAt {
                    groups[groupIndex].buckets[bucketIndex].resetText = quotaResetText(reset, countdown: prefs.show_countdown)
                }
            }
        }
        if var meters = menuBarMeters {
            for index in meters.indices {
                meters[index].amount = prefs.display == "used" ? meters[index].used : meters[index].remaining
                if let reset = meters[index].resetsAt {
                    meters[index].resetText = quotaResetText(reset, countdown: prefs.show_countdown)
                }
            }
            menuBarMeters = meters
        }
        if var head = headline {
            head.amount = prefs.display == "used" ? head.used : head.remaining
            if let reset = head.resetsAt {
                head.resetText = quotaResetText(reset, countdown: prefs.show_countdown)
            }
            headline = head
        }
        if var readings = metrics {
            for index in readings.indices {
                readings[index].display = prefs.display
                if readings[index].automatic, let head = headline {
                    readings[index].used = head.used
                    readings[index].label = "Antigravity · " + head.label
                }
            }
            metrics = readings
        }
    }
}

func quotaResetText(_ reset: Double, countdown: Bool, now: Double = Date().timeIntervalSince1970) -> String {
    guard reset > now else { return "已到重置时间，等待更新" }
    if !countdown { return "重置于 " + Date(timeIntervalSince1970: reset).formatted(date: .abbreviated, time: .shortened) }
    let minutes = max(1, Int((reset - now) / 60))
    if minutes >= 1440 { return "\(minutes / 1440)天\(minutes % 1440 / 60)小时后重置" }
    if minutes >= 60 { return "\(minutes / 60)小时\(minutes % 60)分后重置" }
    return "\(minutes)分钟后重置"
}

func quotaIsLow(used: Double?, updated: Double?, reset: Double?, preferences: Preferences,
                now: Double = Date().timeIntervalSince1970) -> Bool {
    guard preferences.low_quota_warning, let used, used.isFinite, let updated,
          now - updated <= Double(preferences.stale_minutes * 60), reset.map({ $0 > now }) ?? true else { return false }
    return 100 - used <= Double(preferences.low_quota_threshold)
}

// MARK: - Data loading

/// The settings the menu bar app needs, read from the shared settings file.
///
/// The card visibility and the refresh interval must not depend on a query
/// succeeding, so they come from disk rather than from a payload.
private struct FileStamp: Equatable {
    var modified: Date?
    var size: Int?
    static let none = FileStamp(modified: nil, size: nil)
}

@MainActor
final class AppSettings: ObservableObject {
    @Published private(set) var preferences = Preferences()
    @Published private(set) var catalog: [MenuBarMetric] = []
    var showCodex: Bool { preferences.show_codex }
    var showOpenCode: Bool { preferences.show_opencode }
    var refreshMinutes: Int { preferences.refresh_minutes }
    var menuBarItems: [MetricID] { preferences.menu_bar_items }
    var opencodeCLIPath: String { preferences.opencode_cli }
    var staleMinutes: Int { preferences.stale_minutes }
    private let load: () throws -> SettingsPayload

    private let file: URL
    private var stamp = FileStamp.none
    private var watcher: Timer?
    /// Called after the settings file changes on disk.
    var onChange: (() -> Void)?

    init(file: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/CodexUsage/settings.json"),
         load: @escaping () throws -> SettingsPayload = { try SettingsPayload.load() }) {
        self.file = file
        self.load = load
        stamp = fileStamp()
        reload()
        // The settings window also posts a distributed notification, but that
        // can be missed (a suspended app, a different launchd session). Polling
        // the file is cheap and always correct.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reloadIfChanged() }
        }
        timer.tolerance = 0.4
        RunLoop.main.add(timer, forMode: .common)
        watcher = timer
    }

    private func fileStamp() -> FileStamp {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) else {
            return .none
        }
        let modified = attributes[.modificationDate] as? Date
        let size = (attributes[.size] as? NSNumber)?.intValue
        return FileStamp(modified: modified, size: size)
    }

    @discardableResult
    func reloadIfChanged() -> Bool {
        let current = fileStamp()
        guard current != stamp else { return false }
        guard reload() else { return false }
        stamp = current
        onChange?()
        return true
    }

    @discardableResult
    private func reload() -> Bool {
        guard let payload = try? load() else { return false }
        preferences = payload.settings
        catalog = payload.metrics
        return true
    }

}

@MainActor
final class UsageStore: ObservableObject {
    @Published var model: UIModel?
    @Published var claude: ClaudeReport?
    private var claudeLoading = false
    @Published var opencode: OpenCodeModel?
    @Published var antigravity: AntigravityModel?
    private(set) var codexQuotaRevision = 0
    private(set) var openCodeQuotaRevision = 0
    private(set) var antigravityQuotaRevision = 0
    @Published var refreshing = false
    @Published var opencodeRefreshing = false
    @Published var antigravityRefreshing = false
    @Published var message: String?
    @Published var opencodeMessage: String?
    @Published var antigravityMessage: String?
    var onModel: ((UIModel?) -> Void)?

    let deepseek = DeepSeekStore()
    let updater: UpdateManager
    private let script: URL
    let settings: AppSettings
    private var appliedPreferences: Preferences

    init(settings: AppSettings? = nil, script: URL = SettingsPayload.script) {
        self.script = script
        self.updater = UpdateManager(settingsScript: script)
        self.settings = settings ?? AppSettings()
        self.appliedPreferences = self.settings.preferences
        // The settings window writes the file; a missed notification still
        // reaches the menu bar through this.
        self.settings.onChange = { [weak self] in self?.settingsChanged() }
        deepseek.onChange = { [weak self] in
            guard let self else { return }
            self.onModel?(self.model)
        }
    }

    private func settingsChanged() {
        let current = settings.preferences
        let previous = appliedPreferences
        appliedPreferences = current
        model?.applyPreferences(current)
        opencode?.applyPreferences(current)
        antigravity?.applyPreferences(current)
        if !current.needsAntigravity {
            antigravity = nil
            antigravityMessage = nil
        }
        updater.syncSkippedVersion(current.skipped_version)
        objectWillChange.send()
        onModel?(model)
        if current.needsQuery(comparedTo: previous, provider: "codex") { refreshCodex() }
        if current.needsQuery(comparedTo: previous, provider: "opencode") { refreshOpenCode() }
        if current.needsQuery(comparedTo: previous, provider: "claude") { refreshClaude() }
        if current.needsQuery(comparedTo: previous, provider: "antigravity") { refreshAntigravity() }
        if current.needsDeepSeek != previous.needsDeepSeek { deepseek.refresh(enabled: current.needsDeepSeek) }
    }

    func refresh() {
        onModel?(model)
        refreshCodex()
        refreshOpenCode()
        refreshClaude()
        refreshAntigravity()
        deepseek.refresh(enabled: settings.preferences.needsDeepSeek)
    }

    private func refreshClaude() {
        guard settings.preferences.show_claude || settings.menuBarItems.contains(where: { $0.provider == "claude" }) else {
            claude = nil
            return
        }
        guard !claudeLoading else { return }
        claudeLoading = true
        Task {
            let report = await ClaudeReport.load()
            claudeLoading = false
            guard settings.preferences.show_claude || settings.menuBarItems.contains(where: { $0.provider == "claude" }) else { return }
            claude = report
            onModel?(model)
        }
    }

    var deepSeekMetrics: [MenuBarMetric] {
        settings.catalog.filter { $0.provider == "deepseek" }.map { definition in
            deepseek.balance?.menuMetric(definition, updated: deepseek.updatedAt) ?? definition
        }
    }

    var claudeMetrics: [MenuBarMetric] {
        settings.catalog.filter { $0.provider == "claude" }.map { definition in
            var metric = definition
            metric.used = claude?.windows.first { $0.key == metric.meter }?.used
            metric.updated = claude?.updated
            return metric
        }
    }

    private func refreshCodex() {
        guard !refreshing, settings.showCodex || settings.menuBarItems.contains(where: { $0.provider == "codex" }) else { return }
        let preferences = settings.preferences
        refreshing = true
        let script = self.script
        DispatchQueue.global(qos: .utility).async {
            let (model, error) = Self.loadCodex(script: script) { partial in
                DispatchQueue.main.async {
                    guard !self.settings.preferences.needsQuery(comparedTo: preferences, provider: "codex") else { return }
                    var updated = partial
                    updated.tokens = self.model?.tokens
                    updated.history = self.model?.history ?? []
                    updated.tokensSource = self.model?.tokensSource
                    updated.tokensNote = self.model?.tokensNote
                    updated.tokensLabel = self.model?.tokensLabel
                    updated.applyPreferences(self.settings.preferences)
                    self.codexQuotaRevision += 1
                    self.model = updated
                    self.message = nil
                    self.onModel?(updated)
                }
            }
            DispatchQueue.main.async {
                self.refreshing = false
                guard !self.settings.preferences.needsQuery(comparedTo: preferences, provider: "codex") else {
                    self.refreshCodex()
                    return
                }
                if var model {
                    model.applyPreferences(self.settings.preferences)
                    if model.headline != nil && model.error == nil && model.quotaUpdated != self.model?.quotaUpdated {
                        self.codexQuotaRevision += 1
                    }
                    self.model = model
                    self.message = nil
                    self.onModel?(model)
                } else {
                    self.message = error
                    self.onModel?(self.model)
                }
            }
        }
    }

    private func refreshOpenCode() {
        guard !opencodeRefreshing, settings.showOpenCode || settings.menuBarItems.contains(where: { $0.provider == "opencode" }) else { return }
        let preferences = settings.preferences
        opencodeRefreshing = true
        let script = self.script
        DispatchQueue.global(qos: .utility).async {
            let (model, error) = Self.loadOpenCode(script: script)
            DispatchQueue.main.async {
                self.opencodeRefreshing = false
                guard !self.settings.preferences.needsQuery(comparedTo: preferences, provider: "opencode") else {
                    self.refreshOpenCode()
                    return
                }
                if var model {
                    model.applyPreferences(self.settings.preferences)
                    if model.available && model.error == nil { self.openCodeQuotaRevision += 1 }
                    self.opencode = model
                    self.opencodeMessage = nil
                } else {
                    self.opencodeMessage = error
                }
                self.onModel?(self.model)
            }
        }
    }

    private nonisolated static func loadOpenCode(script: URL) -> (OpenCodeModel?, String?) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, "--opencode-json"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (nil, "无法启动 OpenCode 查询")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if let model = try? decoder.decode(OpenCodeModel.self, from: data) {
            return (model, nil)
        }
        return (nil, "OpenCode 查询失败")
    }

    private func refreshAntigravity() {
        guard settings.preferences.needsAntigravity else {
            antigravity = nil
            antigravityMessage = nil
            return
        }
        guard !antigravityRefreshing else { return }
        let preferences = settings.preferences
        antigravityRefreshing = true
        let script = self.script
        DispatchQueue.global(qos: .utility).async {
            let (model, error) = Self.loadAntigravity(script: script)
            DispatchQueue.main.async {
                self.antigravityRefreshing = false
                guard self.settings.preferences.needsAntigravity else {
                    self.antigravity = nil
                    self.antigravityMessage = nil
                    return
                }
                guard !self.settings.preferences.needsQuery(comparedTo: preferences, provider: "antigravity") else {
                    self.refreshAntigravity()
                    return
                }
                if var model {
                    model.applyPreferences(self.settings.preferences)
                    if model.available && model.error == nil && !model.groups.isEmpty {
                        self.antigravityQuotaRevision += 1
                    }
                    self.antigravity = model
                    self.antigravityMessage = nil
                } else {
                    self.antigravityMessage = error
                }
                self.onModel?(self.model)
            }
        }
    }

    private nonisolated static func loadAntigravity(script: URL) -> (AntigravityModel?, String?) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, "--antigravity-json"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (nil, "无法启动 Antigravity 查询")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if let model = try? decoder.decode(AntigravityModel.self, from: data) {
            return (model, nil)
        }
        return (nil, "Antigravity 查询失败")
    }

    private nonisolated static func loadCodex(script: URL, onQuota: @escaping (UIModel) -> Void) -> (UIModel?, String?) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, "--ui-stream"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (nil, "无法启动额度查询")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var buffer = Data()
        var latest: UIModel?
        var publishedQuota = false
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<newline])
                buffer.removeSubrange(...newline)
                if let model = try? decoder.decode(UIModel.self, from: line) {
                    latest = model
                    if !publishedQuota && model.headline != nil && model.error == nil {
                        onQuota(model)
                        publishedQuota = true
                    }
                }
            }
        }
        // Accept a complete final record even if the producer omits its trailing newline.
        if !buffer.isEmpty, let model = try? decoder.decode(UIModel.self, from: buffer) { latest = model }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return (nil, "额度查询失败，请稍后重试") }
        return latest.map { ($0, nil) } ?? (nil, "无法解析额度数据")
    }

}

// MARK: - Menu bar icon

@MainActor
enum StatusIcon {
    static func values(selected: [MetricID], catalog: [MenuBarMetric], readings: [MenuBarMetric],
                       staleMinutes: Int, now: Double = Date().timeIntervalSince1970) -> [MenuBarValue] {
        selected.map { id in
            let definition = catalog.first { $0.id == id }
            guard let metric = readings.first(where: { $0.id == id }) ?? definition else {
                return MenuBarValue(label: id.provider, value: "—", tooltip: "所选指标暂不可用")
            }
            let stale = metric.updated.map { now - $0 > Double(staleMinutes * 60) } ?? false
            return metric.reading(used: metric.used, display: definition?.display ?? metric.display, stale: stale)
        }
    }

    static func make(values: [MenuBarValue], icon: UIModel.Icon?) -> NSImage {
        MenuBarRenderer.make(values: values, icon: icon)
    }

}

// MARK: - App delegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let store = UsageStore()
    private(set) var refreshTimer: Timer?
    private var updateTimer: Timer?
    private var settingsObserver: NSObjectProtocol?
    private var activePopoverID: UUID?
    private var chartPanel: NSPanel?
    private var chartPanelState = ChartPanelState()
    private var hideWorkItem: DispatchWorkItem?
    private var panelGeneration = 0
    private var hoverPresence = ChartHoverPresence()
    private var chartPanelAnchorID: String?
    private var chartPanelHiding = false
    private var chartPanelSlide: CGFloat = 12

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(CommandLine.arguments.contains("--show-popover") ? .regular : .accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            button.image = StatusIcon.make(values: [MenuBarValue(label: "用量", value: "—", tooltip: "正在读取额度")], icon: nil)
            button.toolTip = "Codex 额度"
        }
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        store.onModel = { [weak self] model in self?.apply(model) }
        settingsObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("local.codexusage.settingsChanged"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let refreshRequested = notification.userInfo?["refresh"] as? Bool == true
            Task { @MainActor in
                guard let self else { return }
                let changed = self.store.settings.reloadIfChanged()
                if refreshRequested && !changed { self.store.refresh() }
            }
        }
        store.refresh()
        scheduleUpdateChecks()
        if CommandLine.arguments.contains("--show-popover") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.togglePopover() }
        }
        #if DEBUG
        if CommandLine.arguments.contains("--preview") {
            Preview.captureWhenReady(store: store, attempts: 40)
        }
        if CommandLine.arguments.contains("--preview-chart") {
            Preview.captureChartWhenReady(store: store, attempts: 40)
        }
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        updateTimer?.invalidate()
        if let settingsObserver {
            DistributedNotificationCenter.default().removeObserver(settingsObserver)
        }
    }

    private func scheduleUpdateChecks() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.store.settings.preferences.auto_check_updates else { return }
            self.store.updater.checkForUpdates(manual: false, showHUD: false)
        }
        updateTimer?.invalidate()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.store.settings.preferences.auto_check_updates else { return }
                self.store.updater.checkForUpdates(manual: false, showHUD: false)
            }
        }
    }

    private func apply(_ model: UIModel?) {
        let values = StatusIcon.values(selected: store.settings.menuBarItems, catalog: store.settings.catalog,
                                       readings: (model?.metrics ?? []) + (store.opencode?.metrics ?? []) + store.claudeMetrics + store.deepSeekMetrics + (store.antigravity?.metrics ?? []),
                                       staleMinutes: store.settings.staleMinutes)
        let prefs = store.settings.preferences
        let icon = UIModel.Icon(labelSize: Double(prefs.label_size), valueSize: Double(prefs.value_size),
                                weight: prefs.weight, width: Double(prefs.width), valueOffset: Double(prefs.value_offset))
        statusItem.button?.image = StatusIcon.make(values: values, icon: icon)
        statusItem.button?.toolTip = values.map(\.tooltip).joined(separator: "\n")
        statusItem.button?.setAccessibilityLabel(values.map(\.label).joined(separator: "、"))
        statusItem.button?.setAccessibilityValue(values.map(\.value).joined(separator: "、"))
        schedule(minutes: store.settings.refreshMinutes)
    }

    func schedule(minutes: Int) {
        let interval = TimeInterval(max(1, minutes) * 60)
        guard refreshTimer?.isValid != true || refreshTimer?.timeInterval != interval else { return }
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: interval,
                                            repeats: true) { [weak self] _ in
            Task { @MainActor in self?.store.refresh() }
        }
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        let openID = UUID()
        activePopoverID = openID
        let controller = NSHostingController(rootView: PopoverView(
            store: store,
            openID: openID,
            onHoverChange: { [weak self] rowID, hovering, days, models, anchor in
                guard let self, self.activePopoverID == openID, self.popover.isShown else { return }
                self.chartHoverChanged(rowID: rowID, hovering: hovering, days: days,
                                       models: models, anchor: anchor)
            }
        ))
        if #available(macOS 13.0, *) {
            controller.sizingOptions = [.preferredContentSize]
        }
        popover.contentViewController = controller
        if let button = statusItem.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
        store.refresh()
    }

    private func chartHoverChanged(rowID: String, hovering: Bool, days: [UIModel.Day],
                                   models: ModelBreakdown?, anchor: NSRect) {
        hoverLog("row hover=\(hovering) days=\(days.count)")
        if hovering && days.count > 1 {
            hoverPresence.rowID = rowID
            cancelHide()
            showChartPanel(rowID: rowID, days: days, models: models, anchor: anchor)
        } else if hoverPresence.rowID == rowID {
            hoverPresence.leaveRow(rowID)
            scheduleHide()
        }
    }

    private func panelHoverChanged(_ hovering: Bool) {
        hoverPresence.panel = hovering
        if hovering { cancelHide() } else { scheduleHide() }
    }

    private func scheduleHide() {
        cancelHide()
        guard hoverPresence.shouldHide else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.hoverPresence.shouldHide else { return }
            self.hideChartPanel()
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: item)
    }

    private func cancelHide() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
    }

    private func showChartPanel(rowID: String, days: [UIModel.Day],
                                models: ModelBreakdown?, anchor: NSRect) {
        hoverLog("showChartPanel days=\(days.count) panel=\(chartPanel != nil)")
        guard days.count > 1,
              let popoverWindow = popover.contentViewController?.view.window else { return }
        let size = UsageChartPanel.size
        let visible = (popoverWindow.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = chartPanelFrame(size: size, anchor: anchor,
                               popover: popoverWindow.frame, visible: visible)

        let panel: NSPanel
        if let existing = chartPanel {
            panel = existing
        } else {
            panel = UsageChartPanel(frame: frame, state: chartPanelState) { [weak self] hovering in
                self?.panelHoverChanged(hovering)
            }
            chartPanel = panel
        }
        if chartPanelState.days != days { chartPanelState.days = days }
        if chartPanelState.models != models { chartPanelState.models = models }
        let hidden = !panel.isVisible
        let switchedRow = chartPanelAnchorID != rowID
        // Repeated enters/data updates must not cancel an in-flight entrance.
        guard hidden || switchedRow || chartPanelHiding else { return }
        chartPanelHiding = false
        chartPanelAnchorID = rowID
        chartPanelSlide = frame.midX < popoverWindow.frame.midX ? -12 : 12
        panel.appearance = popoverWindow.effectiveAppearance
        if hidden || switchedRow {
            chartPanelState.dayHover.clear()
            chartPanelState.presentationID = UUID()
        }
        panelGeneration += 1
        if hidden {
            panel.setFrame(frame.offsetBy(dx: chartPanelSlide, dy: 0), display: false)
            panel.alphaValue = 0
            panel.orderFront(nil)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 1
        }
    }

    private func hideChartPanel() {
        hideWorkItem = nil
        guard let panel = chartPanel, panel.isVisible else { return }
        chartPanelHiding = true
        let target = panel.frame.offsetBy(dx: chartPanelSlide, dy: 0)
        panelGeneration += 1
        let generation = panelGeneration
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(target, display: true)
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.panelGeneration == generation else { return }
                panel.orderOut(nil)
                self.chartPanelHiding = false
                panel.alphaValue = 1
            }
        }
    }

    private func hideChartPanelImmediately() {
        cancelHide()
        hoverPresence = ChartHoverPresence()
        chartPanelHiding = false
        chartPanelAnchorID = nil
        panelGeneration += 1
        chartPanel?.orderOut(nil)
    }

    private func showContextMenu() {
        let menu = NSMenu()
        menu.addItem(item("立即查询额度", #selector(refreshNow), "r"))
        menu.addItem(item("打开用量页面", #selector(openUsage), ""))
        if let update = store.updater.availableUpdate, let ver = update.latestVersion {
            menu.addItem(item("发现新版本 v\(ver)…", #selector(openUpdateHUD), ""))
        } else {
            menu.addItem(item("检查更新…", #selector(checkForUpdates), ""))
        }
        menu.addItem(item("设置…", #selector(openSettings), ","))
        menu.addItem(.separator())
        menu.addItem(item("退出", #selector(quit), "q"))
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func refreshNow() { store.refresh() }

    @objc private func checkForUpdates() {
        store.updater.checkForUpdates(manual: true, showHUD: true)
    }

    @objc private func openUpdateHUD() {
        store.updater.presentAvailableUpdate()
    }

    @objc private func openUsage() {
        AppLinks.openUsage(showCodex: store.settings.showCodex, openCodeURL: store.opencode?.usageUrl,
                           showOpenCode: store.settings.showOpenCode, showClaude: store.settings.preferences.show_claude,
                           showAntigravity: store.settings.preferences.show_antigravity)
    }

    @objc private func openSettings() {
        AppLinks.openSettings()
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

extension AppDelegate: NSPopoverDelegate {
    func popoverWillClose(_ notification: Notification) {
        activePopoverID = nil
        hideChartPanelImmediately()
    }
}

// MARK: - Popover content


@MainActor
enum AppLinks {
    static func usageURL(showCodex: Bool, openCodeURL: String?, showOpenCode: Bool = true,
                         showClaude: Bool = false, showAntigravity: Bool = false) -> URL {
        if showCodex { return URL(string: "https://chatgpt.com/codex/settings/usage")! }
        if !showOpenCode && showClaude { return URL(string: "https://claude.ai/settings/usage")! }
        if !showOpenCode && showAntigravity { return URL(string: "https://antigravity.google")! }
        if !showOpenCode { return URL(string: "https://platform.deepseek.com/usage")! }
        if let text = openCodeURL, let url = URL(string: text), ["https", "http"].contains(url.scheme) { return url }
        return URL(string: "https://opencode.ai/console")!
    }

    static func openUsage(showCodex: Bool, openCodeURL: String?, showOpenCode: Bool,
                          showClaude: Bool = false, showAntigravity: Bool = false) {
        NSWorkspace.shared.open(usageURL(showCodex: showCodex, openCodeURL: openCodeURL,
                                         showOpenCode: showOpenCode, showClaude: showClaude,
                                         showAntigravity: showAntigravity))
    }

    static func settingsURL(beside bundle: URL = Bundle.main.bundleURL) -> URL? {
        let sibling = bundle.deletingLastPathComponent().appendingPathComponent("Codex Usage Settings.app")
        return FileManager.default.fileExists(atPath: sibling.path) ? sibling
            : NSWorkspace.shared.urlForApplication(withBundleIdentifier: "local.codexusage.settings")
    }

    static func openSettings() {
        if let url = settingsURL() { NSWorkspace.shared.open(url) }
        else {
            let alert = NSAlert()
            alert.messageText = "未找到设置程序"
            alert.informativeText = "请将设置程序与菜单栏应用放在同一目录，或重新安装。"
            alert.runModal()
        }
    }
}

enum ProviderCardID: String, CaseIterable {
    case codex, opencode, deepseek, claude, antigravity

    static func order(from saved: String) -> [Self] {
        var order: [Self] = []
        for id in saved.split(separator: ",").compactMap({ Self(rawValue: String($0)) }) + allCases {
            if !order.contains(id) { order.append(id) }
        }
        return order
    }

    static func reordered(_ order: [Self], moving source: Self, to target: Self,
                          settings: Preferences) -> [Self]? {
        let slots = order.indices.filter { order[$0].isVisible(in: settings) }
        var visible = slots.map { order[$0] }
        guard source != target, let from = visible.firstIndex(of: source),
              let to = visible.firstIndex(of: target) else { return nil }
        visible.insert(visible.remove(at: from), at: to)
        var result = order
        for (slot, card) in zip(slots, visible) { result[slot] = card }
        return result
    }

    func isVisible(in settings: Preferences) -> Bool {
        switch self {
        case .codex: return settings.show_codex
        case .opencode: return settings.show_opencode
        case .claude: return settings.show_claude
        case .deepseek: return settings.show_deepseek
        case .antigravity: return settings.show_antigravity
        }
    }
}

private struct ProviderTitleBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct ProviderCardTitle: View {
    let title: String

    var body: some View {
        Text(title).font(.system(size: 13.5, weight: .semibold))
            .anchorPreference(key: ProviderTitleBounds.self, value: .bounds) { $0 }
    }
}

private struct ProviderFrames: PreferenceKey {
    static let defaultValue: [ProviderCardID: CGRect] = [:]
    static func reduce(value: inout [ProviderCardID: CGRect], nextValue: () -> [ProviderCardID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private final class SectionDrag: ObservableObject {
    @Published var source: ProviderCardID?
    @Published var translation: CGFloat = 0
    var frames: [ProviderCardID: CGRect] = [:]

    func destination(in visible: [ProviderCardID]) -> ProviderCardID? {
        guard let source, let frame = frames[source] else { return nil }
        let center = frame.midY + translation
        if translation > 0 {
            return visible.last { id in
                guard let other = frames[id] else { return false }
                return other.midY > frame.midY && center >= other.midY
            } ?? source
        }
        return visible.first { id in
            guard let other = frames[id] else { return false }
            return other.midY < frame.midY && center <= other.midY
        } ?? source
    }

    func offset(for id: ProviderCardID, target: ProviderCardID?) -> CGFloat {
        guard let source, let start = frames[source], let target, let end = frames[target],
              let row = frames[id] else { return 0 }
        if id == source { return translation }
        if row.midY > start.midY && row.midY <= end.midY { return -start.height }
        if row.midY < start.midY && row.midY >= end.midY { return start.height }
        return 0
    }

    func clear() {
        source = nil
        translation = 0
    }
}

struct ModelBreakdown: Equatable {
    var days: Int
    var models: [OpenCodeModel.ModelUsage]
}

typealias ChartHoverHandler = (String, Bool, [UIModel.Day], ModelBreakdown?, NSRect) -> Void

@MainActor
struct PopoverView: View {
    @ObservedObject var store: UsageStore
    @StateObject private var drag = SectionDrag()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("providerCardOrder") private var savedOrder = ""
    let openID: UUID
    var animateBar = true
    var onHoverChange: ChartHoverHandler?

    var body: some View {
        let maximumHeight = max(120, min(680, (NSScreen.main?.visibleFrame.height ?? 800) - 140))
        VStack(spacing: 0) {
            PopoverUpdateBanner(updater: store.updater)
            ViewThatFits(in: .vertical) {
                content.padding(.horizontal, 16).padding(.vertical, 4)
                ScrollView { content.padding(.horizontal, 16).padding(.vertical, 4) }
            }
            .frame(maxHeight: maximumHeight)
            Divider()
            footer.padding(12)
        }
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .background(VisualEffectView().ignoresSafeArea())
    }

    private var content: some View {
        let order = ProviderCardID.order(from: savedOrder)
        let visible = order.filter { $0.isVisible(in: store.settings.preferences) }
        let target = drag.destination(in: visible)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(visible, id: \.self) { id in
                let lifted = drag.source == id
                providerSection(id)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
                    .overlay(alignment: .top) {
                        if id != visible.first && drag.source == nil { Divider() }
                    }
                    .background {
                        if lifted {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(.regularMaterial)
                                .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
                                .padding(.horizontal, -7)
                        }
                    }
                    .overlayPreferenceValue(ProviderTitleBounds.self) { anchor in
                        GeometryReader { geometry in
                            if let anchor, visible.count > 1 {
                                let title = geometry[anchor]
                                Color.clear
                                    .frame(width: title.width + 4, height: title.height + 6)
                                    .contentShape(Rectangle())
                                    .position(x: title.midX, y: title.midY)
                                    .gesture(reorderGesture(id, order: order, visible: visible))
                                    .help("拖动标题调整顺序")
                            }
                        }
                    }
                    .offset(y: drag.offset(for: id, target: target))
                    .animation(lifted || reduceMotion ? nil : .easeOut(duration: 0.18), value: target)
                    .zIndex(lifted ? 1 : 0)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: ProviderFrames.self,
                                               value: [id: geometry.frame(in: .named("providerList"))])
                    })
            }
        }
        .coordinateSpace(name: "providerList")
        .onPreferenceChange(ProviderFrames.self) { drag.frames = $0 }
        .onDisappear { drag.clear() }
    }

    @ViewBuilder private func providerSection(_ id: ProviderCardID) -> some View {
        switch id {
        case .codex: codexCard
        case .opencode:
            OpenCodeCard(store: store, openID: openID, animateBar: animateBar, onHoverChange: onHoverChange)
        case .claude:
            VStack(alignment: .leading, spacing: 13) {
                ProviderCardTitle(title: "Claude 额度")
                if let report = store.claude, let first = report.windows.first {
                    let display = store.settings.preferences.display
                    let mode = display == "used" ? "已用" : "剩余"
                    let amount = first.amount(display: display)
                    QuotaGauge(label: first.label, mode: mode, amount: amount, fraction: amount / 100,
                               format: .percent, animate: animateBar).id(report.updated)
                    if let reset = first.reset {
                        Text(quotaResetText(reset, countdown: store.settings.preferences.show_countdown))
                            .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    }
                    ForEach(report.windows.dropFirst()) { window in
                        HStack {
                            Text(window.label)
                            Spacer()
                            Text("\(mode) \(Int(window.amount(display: display).rounded()))%").monospacedDigit()
                        }.font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    let low = report.windows.filter {
                        quotaIsLow(used: $0.used, updated: report.updated, reset: $0.reset, preferences: store.settings.preferences)
                    }.map(\.label)
                    if !low.isEmpty { LowQuotaNotice(labels: low) }
                    if let stamp = report.updated {
                        Text("更新于 \(Date(timeIntervalSince1970: stamp).formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(store.claude?.statusText ?? "正在读取 Claude Code…")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
        case .deepseek:
            DeepSeekCard(store: store.deepseek, animate: animateBar,
                         showBreakdown: store.settings.preferences.deepseek_show_breakdown) { ProviderCardTitle(title: $0) }
        case .antigravity:
            AntigravityCard(store: store, animateBar: animateBar)
        }
    }

    private func reorderGesture(_ id: ProviderCardID, order: [ProviderCardID],
                                visible: [ProviderCardID]) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("providerList"))
            .onChanged { value in
                if drag.source == nil { drag.source = id }
                drag.translation = value.location.y - value.startLocation.y
            }
            .onEnded { value in
                let bounds = drag.frames.values.reduce(CGRect.null) { $0.union($1) }
                withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.94)) {
                    if bounds.contains(value.location), let target = drag.destination(in: visible),
                       let moved = ProviderCardID.reordered(order, moving: id, to: target,
                                                          settings: store.settings.preferences) {
                        savedOrder = moved.map(\.rawValue).joined(separator: ",")
                    }
                    drag.clear()
                }
            }
    }

    private var codexCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            if let model = store.model {
                let prefs = store.settings.preferences
                let windows = model.popupWindows(prefs)
                let chosen = windows.first { $0.key == prefs.window && $0.available }
                    ?? windows.first { $0.available }
                VStack(alignment: .leading, spacing: 8) {
                    if let chosen, let amount = chosen.amount, let used = chosen.used {
                        quotaBlock(UIModel.Headline(label: chosen.label, mode: model.mode, amount: amount,
                                                    used: used, remaining: 100 - used), window: chosen)
                    } else if prefs.codex_show_quota && (prefs.codex_show_primary || prefs.codex_show_secondary) && windows.isEmpty {
                        Text("暂无额度数据")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(windows.filter { $0.key != chosen?.key }) { other in
                        otherWindow(other, mode: model.mode)
                    }
                    let lowQuota = model.lowQuota.filter { label in windows.contains { $0.label == label } }
                    if !lowQuota.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                            Text("\(lowQuota.joined(separator: "、"))剩余额度偏低")
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    }
                    if model.authRequired == true {
                        LoginRow(message: "未登录 Codex",
                                 command: "codex login; echo '登录完成，可关闭此窗口'",
                                 help: "在终端中执行 codex login")
                    } else if let error = model.error ?? store.message {
                        Text(error)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                summary(model)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(store.message ?? "正在查询额度…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            ProviderCardTitle(title: "Codex 额度")
            if let plan = store.model?.plan, !plan.isEmpty {
                Text(plan.uppercased())
                    .font(.system(size: 8.5, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .foregroundStyle(.secondary)
                    .help("ChatGPT 套餐：\(plan)")
            }
            Spacer()
            Button { store.refresh() } label: {
                Group {
                    if store.refreshing {
                        ProgressView().controlSize(.small).scaleEffect(0.7)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                }
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .help("立即查询额度")
            .disabled(store.refreshing)
        }
    }

    private func quotaBlock(_ headline: UIModel.Headline, window: UIModel.Window?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            QuotaGauge(label: headline.label, mode: headline.mode, amount: headline.amount,
                      fraction: headline.amount / 100, format: .percent, animate: animateBar)
                .id(store.codexQuotaRevision)
            if let reset = window?.resetText {
                Text(reset)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func otherWindow(_ window: UIModel.Window, mode: String) -> some View {
        HStack(spacing: 8) {
            Text(periodLabel(window.label)).font(.system(size: 11.5)).foregroundStyle(.secondary)
            Spacer()
            if window.available, let amount = window.amount {
                Text("\(mode) \(Int(amount.rounded()))%")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else {
                Text(window.status ?? "未提供")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .help(window.reason ?? "")
            }
        }
    }

    private func summary(_ model: UIModel) -> some View {
        UsageSummaryView(tokensText: store.settings.preferences.show_tokens ? model.tokens?.text : nil, tokensLabel: model.tokens?.label,
                         updated: model.updated,
                         stale: model.stale, history: store.settings.preferences.show_tokens ? model.history : [], source: model.tokensSource,
                         note: "额度来源：\(model.source)。" + (model.tokensNote ?? "本机日志估算，按本机时区统计。")) { hovering, anchor in
            onHoverChange?(openID.uuidString + "-codex", hovering,
                           store.settings.preferences.show_tokens ? model.history : [], nil, anchor)
        }
    }

    private var footer: some View {
        HStack(spacing: 2) {
            FooterButton(icon: "arrow.clockwise", title: "刷新") { store.refresh() }
            FooterButton(icon: "arrow.up.right.square", title: "用量") {
                AppLinks.openUsage(showCodex: store.settings.showCodex, openCodeURL: store.opencode?.usageUrl,
                                   showOpenCode: store.settings.showOpenCode, showClaude: store.settings.preferences.show_claude,
                                   showAntigravity: store.settings.preferences.show_antigravity)
            }
            FooterButton(icon: "gearshape", title: "设置") {
                AppLinks.openSettings()
            }
            FooterButton(icon: "power", title: "退出") { NSApp.terminate(nil) }
        }
    }
}

struct UsageSummaryView: View {
    let tokensText: String?
    var tokensLabel: String? = nil
    let updated: String
    var stale = false
    let history: [UIModel.Day]
    var source: String? = nil
    var note: String? = nil
    var onHover: ((Bool, NSRect) -> Void)?

    var body: some View {
        let timestamp = "更新于 \(updated)" + (source.map { " · " + $0 } ?? "")
        let details = [timestamp, note].compactMap { $0 }.joined(separator: "\n")
        HStack(spacing: 6) {
            if let tokensText {
                Text(tokensText == "待同步" ? "用量待同步" : "\(tokensLabel ?? "今日") \(tokensText)")
                    .font(.system(size: 11.5))
            } else {
                Text(timestamp).font(.system(size: 10.5))
            }
            if stale {
                Text("已过时").font(.system(size: 9, weight: .medium)).foregroundStyle(.orange)
            }
            Spacer(minLength: 4)
            if history.count > 1 {
                Sparkline(days: history)
                    .accessibilityLabel("近 7 日用量")
            }
        }
        .frame(minHeight: 24)
        .foregroundStyle(.secondary)
        .contentShape(Rectangle())
        .overlay(HoverTracking(debugTag: "row") { onHover?($0, $1) })
        .help(details)
        .accessibilityHint(details)
    }
}

// Fixed to the summary/mini-chart top edge, independent of cursor position.
func chartPanelFrame(size: NSSize, anchor: NSRect, popover: NSRect, visible: NSRect) -> NSRect {
    let gap: CGFloat = 2
    let margin: CGFloat = 8
    var y = anchor.maxY - size.height
    y = max(visible.minY + margin, min(y, visible.maxY - size.height - margin))

    let right = popover.maxX + gap
    if right + size.width <= visible.maxX - margin {
        return NSRect(x: right, y: y, width: size.width, height: size.height)
    }
    let left = popover.minX - gap - size.width
    if left >= visible.minX + margin {
        return NSRect(x: left, y: y, width: size.width, height: size.height)
    }
    // No room on either side: drop below the popover, right-aligned.
    var x = popover.maxX - size.width
    x = max(visible.minX + margin, min(x, visible.maxX - size.width - margin))
    let below = popover.minY - gap - size.height
    return NSRect(x: x, y: max(visible.minY + margin, below),
                  width: size.width, height: size.height)
}

struct ChartHoverPresence {
    var rowID: String?
    var panel = false
    var shouldHide: Bool { rowID == nil && !panel }

    mutating func leaveRow(_ id: String) {
        if rowID == id { rowID = nil }
    }
}

final class HoverTrackingView: NSView {
    var onHover: ((Bool, NSRect) -> Void)?
    var onPosition: ((CGPoint?) -> Void)?
    var debugTag = "view"
    private var area: NSTrackingArea?
    private var exitCheck: Timer?
    private(set) var isInside = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        updateTrackingAreas()
        refreshHover()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { report(false) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero,
                                 options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                 owner: self, userInfo: nil)
        addTrackingArea(area)
        self.area = area
        refreshHover()
    }

    func refreshHover(repeatInside: Bool = false) {
        DispatchQueue.main.async { [weak self] in
            // A layout or data refresh must not initiate a hover.
            guard let self, self.isInside else { return }
            self.updateHover(atScreenPoint: NSEvent.mouseLocation, repeatInside: repeatInside)
        }
    }

    func updateHover(atScreenPoint point: NSPoint, repeatInside: Bool = false) {
        guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor else {
            report(false)
            return
        }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        let inside = visibleRect.contains(local)
        report(inside, repeatInside: repeatInside)
        if inside {
            onPosition?(CGPoint(x: local.x - bounds.minX,
                                y: isFlipped ? local.y - bounds.minY : bounds.maxY - local.y))
        }
    }

    private func report(_ inside: Bool, repeatInside: Bool = false) {
        guard inside != isInside || (inside && repeatInside) else { return }
        if inside != isInside {
            isInside = inside
            exitCheck?.invalidate()
            exitCheck = nil
            if inside {
                // AppKit can omit mouseExited when a tracking area or window moves.
                let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] timer in
                    guard let self else { timer.invalidate(); return }
                    self.updateHover(atScreenPoint: NSEvent.mouseLocation)
                }
                RunLoop.main.add(timer, forMode: .common)
                exitCheck = timer
            }
        }
        if !inside { onPosition?(nil) }
        hoverLog("\(debugTag) hover=\(inside)")
        let frame = window.map { $0.convertToScreen(convert(bounds, to: nil)) } ?? .zero
        onHover?(inside, frame)
    }

    override func mouseEntered(with event: NSEvent) { updateHover(atScreenPoint: NSEvent.mouseLocation) }
    override func mouseExited(with event: NSEvent) { report(false) }
    override func mouseMoved(with event: NSEvent) {
        updateHover(atScreenPoint: NSEvent.mouseLocation)
    }
}

struct HoverTracking: NSViewRepresentable {
    var debugTag = "view"
    var onPosition: ((CGPoint?) -> Void)? = nil
    let onHover: (Bool, NSRect) -> Void

    func makeNSView(context: Context) -> HoverTrackingView {
        let view = HoverTrackingView()
        view.onHover = onHover
        view.onPosition = onPosition
        view.debugTag = debugTag
        return view
    }

    func updateNSView(_ view: HoverTrackingView, context: Context) {
        view.onHover = onHover
        view.onPosition = onPosition
        view.debugTag = debugTag
        // New usage can arrive while the pointer has stayed inside the row.
        view.refreshHover(repeatInside: true)
    }
}

final class ChartPanelState: ObservableObject {
    @Published var days: [UIModel.Day] = []
    @Published var models: ModelBreakdown?
    @Published var presentationID = UUID()
    let dayHover = DayHoverState()
}

final class UsageChartPanel: NSPanel {
    static let size = NSSize(width: 300, height: 170)
    init(frame: NSRect, state: ChartPanelState, onHover: @escaping (Bool) -> Void) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.transient, .ignoresCycle]
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        // NSPanel already has an empty contentView; always install the chart.
        let hosting = NSHostingView(rootView: ChartPanelView(state: state, onHover: onHover))
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        contentView = hosting
    }
}

struct ChartPanelView: View {
    @ObservedObject var state: ChartPanelState
    let onHover: (Bool) -> Void

    var body: some View {
        UsageChartCard(days: state.days, models: state.models, hover: state.dayHover)
            .id(state.presentationID)
            .frame(width: UsageChartPanel.size.width, height: UsageChartPanel.size.height)
            .contentShape(Rectangle())
            .overlayPreferenceValue(ChartPlotBounds.self) { anchor in
                GeometryReader { geometry in
                    let plot = anchor.map { geometry[$0] } ?? .zero
                    HoverTracking(debugTag: "panel", onPosition: { point in
                        state.dayHover.update(point: point, plot: plot, count: state.days.count)
                    }) { inside, _ in onHover(inside) }
                }
            }
    }
}

// MARK: - Interactive commands

enum TerminalCommand {
    /// Quotes a path so it can be pasted into a shell safely.
    static func quote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Runs an interactive command in Terminal, for sign-in flows that need a browser.
    static func run(_ command: String) {
        let script = "tell application \"Terminal\"\nactivate\ndo script \""
            + command.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            + "\"\nend tell"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}

struct LoginRow: View {
    let message: String
    let command: String
    let help: String

    var body: some View {
        HStack(spacing: 8) {
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("登录") { TerminalCommand.run(command) }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.primary.opacity(0.10)))
                .foregroundStyle(.primary)
                .help(help)
        }
    }
}

struct LowQuotaNotice: View {
    let labels: [String]
    var body: some View {
        Label(labels.joined(separator: "、") + "剩余额度偏低", systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 10.5)).foregroundStyle(.orange)
    }
}

struct PopoverUpdateBanner: View {
    @ObservedObject var updater: UpdateManager

    var body: some View {
        if let info = updater.availableUpdate, let version = info.latestVersion, !updater.bannerDismissed {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button { updater.presentAvailableUpdate() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.tint)
                            Text("新版本 v\(version)")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.primary)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("查看更新详情")
                    Spacer(minLength: 4)
                    Button("更新") { updater.presentAvailableUpdate() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                        .foregroundStyle(Color.accentColor)
                    Button { updater.dismissBanner() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("本次暂不提示")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.06))
                Divider()
            }
        }
    }
}

// MARK: - OpenCode card

struct OpenCodeCard: View {
    @ObservedObject var store: UsageStore
    let openID: UUID
    var animateBar = true
    var onHoverChange: ChartHoverHandler?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            if let model = store.opencode, model.available {
                quota(model)
                if store.settings.preferences.show_tokens, let stats = model.stats {
                    statsView(stats, model: model)
                }
            } else if store.opencodeRefreshing && store.opencode == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取 OpenCode…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(store.opencode?.reason ?? store.opencodeMessage ?? "未检测到 OpenCode")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("安装 OpenCode 后自动显示 Go 额度与本地统计")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            ProviderCardTitle(title: "OpenCode 额度")
            if store.opencode?.goMeters?.isEmpty == false {
                Text("GO")
                    .font(.system(size: 8.5, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if store.opencodeRefreshing {
                ProgressView().controlSize(.small).scaleEffect(0.7)
            }
        }
    }

    @ViewBuilder
    private func quota(_ model: OpenCodeModel) -> some View {
        if let meters = model.goMeters, let primary = meters.first {
            VStack(alignment: .leading, spacing: 7) {
                QuotaGauge(label: primary.label, mode: model.display == "remaining" ? "剩余" : "已用",
                          amount: primary.amount, fraction: primary.amount / 100,
                          format: .percent, animate: animateBar)
                    .id(store.openCodeQuotaRevision)
                if let reset = primary.resetText {
                    Text(reset).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
            }
            if meters.count > 1 {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) { secondaryMeters(meters, display: model.display) }
                        .fixedSize()
                    VStack(alignment: .leading, spacing: 6) { secondaryMeters(meters, display: model.display) }
                }
            }
            if meters.contains(where: \.limited) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text("Go 额度已用尽，等待重置")
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.orange)
            } else {
                let low = meters.filter {
                    quotaIsLow(used: $0.used, updated: model.updated, reset: $0.resetsAt, preferences: store.settings.preferences)
                }.map(\.label)
                if !low.isEmpty { LowQuotaNotice(labels: low) }
            }
        } else if let budgets = model.budgets, let primary = budgets.first {
            VStack(alignment: .leading, spacing: 7) {
                QuotaGauge(label: primary.label, mode: model.display == "remaining" ? "剩余" : "已用",
                          amount: model.display == "remaining" ? primary.remaining : primary.spent,
                          fraction: budgetFraction(primary, display: model.display),
                          format: .dollars, animate: animateBar)
                    .id(store.openCodeQuotaRevision)
                if let reset = primary.resetText {
                    Text(reset).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
            }
            ForEach(Array(budgets.dropFirst())) { budget in
                HStack(spacing: 8) {
                    Text(budget.label).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(model.display == "remaining" ? "剩余" : "已用") "
                         + dollars(model.display == "remaining" ? budget.remaining : budget.spent))
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        } else if model.showGo == false {
            EmptyView()
        } else if model.limitsStatus == "unsupported" {
            Text("当前 OpenCode 版本暂不支持 Go 额度接口")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        } else if model.limitsStatus != "signed_out" {
            Text(model.error ?? "暂未获取到 OpenCode 额度，请稍后刷新")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        } else {
            LoginRow(message: "未登录 OpenCode Go / Console",
                     command: loginCommand,
                     help: "在终端中执行 opencode auth login")
        }
    }

    private func secondaryMeters(_ meters: [OpenCodeModel.Meter], display: String?) -> some View {
        ForEach(Array(meters.dropFirst())) { meter in
            let amount = "\(Int(meter.amount.rounded()))%"
            HStack(spacing: 5) {
                Text(periodLabel(meter.label))
                Text(amount).monospacedDigit().fontWeight(.medium)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(meter.label) \(display == "remaining" ? "剩余" : "已用") \(amount)")
        }
    }

    /// The CLI to sign in with, honouring the configured path.
    private var loginCommand: String {
        let configured = store.settings.opencodeCLIPath
        let binary = configured.isEmpty ? "opencode" : TerminalCommand.quote(configured)
        return "\(binary) auth login; echo '登录完成，可关闭此窗口'"
    }

    private func statsView(_ stats: OpenCodeModel.Stats, model: OpenCodeModel) -> some View {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let updated = model.updated.map { formatter.string(from: Date(timeIntervalSince1970: $0)) } ?? "—"
        let history = stats.history ?? []
        let note = stats.error ?? "近 \(model.days ?? 7) 日合计：\(stats.totalText) tokens · "
            + statsSubtitle(stats) + modelNote(stats)
        return UsageSummaryView(tokensText: stats.todayText ?? "—", updated: updated,
                                stale: model.updated.map { Date().timeIntervalSince1970 - $0 > Double(store.settings.staleMinutes * 60) } ?? false,
                                history: history, source: "本机统计", note: note) { hovering, anchor in
            onHoverChange?(openID.uuidString + "-opencode", hovering, history,
                           ModelBreakdown(days: model.days ?? 7, models: stats.models ?? []), anchor)
        }
    }

    private func statsSubtitle(_ stats: OpenCodeModel.Stats) -> String {
        var parts: [String] = []
        if let cost = stats.cost {
            parts.append(dollars(cost))
        }
        parts.append("\(stats.sessions) 会话")
        parts.append("\(stats.activeDays) 天活跃")
        parts.append("连续 \(stats.streak) 天")
        return parts.joined(separator: " · ")
    }

    private func modelNote(_ stats: OpenCodeModel.Stats) -> String {
        guard let models = stats.models, !models.isEmpty else { return "" }
        let top = models.prefix(5).map { "\($0.id) \(Int(($0.share ?? 0).rounded()))%" }
        let rest = models.count > top.count ? " 等 \(models.count) 个" : ""
        return " · 模型：" + top.joined(separator: "、") + rest
    }

    private func budgetFraction(_ budget: OpenCodeModel.Budget, display: String?) -> Double {
        budget.limit > 0 ? max(0, min(1, (display == "remaining" ? budget.remaining : budget.spent) / budget.limit)) : 0
    }
}

// MARK: - Antigravity card

struct AntigravityCard: View {
    @ObservedObject var store: UsageStore
    var animateBar = true

    var body: some View {
        let prefs = store.settings.preferences
        let display = prefs.display
        let mode = display == "used" ? "已用" : "剩余"
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 6) {
                ProviderCardTitle(title: "Antigravity 额度")
                Spacer()
                if store.antigravityRefreshing {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                }
            }
            if let model = store.antigravity, model.available {
                let groups = model.popupGroups(prefs)
                if !groups.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(groups) { group in
                            groupView(group, mode: mode)
                        }
                    }
                    let visibleBuckets = groups.flatMap(\.buckets)
                    if visibleBuckets.contains(where: \.limited) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                            Text("部分模型分组额度已用尽，等待重置")
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    } else {
                        let low = visibleBuckets.filter {
                            quotaIsLow(used: $0.used, updated: model.updated, reset: $0.resetsAt, preferences: prefs)
                        }.map { ($0.shortGroup ?? $0.groupLabel) + " " + periodLabel($0.label) }
                        if !low.isEmpty { LowQuotaNotice(labels: low) }
                    }
                }
                if model.authRequired == true {
                    LoginRow(message: "未登录 Antigravity",
                             command: loginCommand,
                             help: "在终端中执行 agy acp --login")
                } else if let error = model.error ?? store.antigravityMessage {
                    Text(error)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if groups.isEmpty {
                    Text("暂无显示的额度窗口")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                if let stamp = model.updated {
                    let stale = Date().timeIntervalSince1970 - stamp > Double(prefs.stale_minutes * 60)
                    HStack(spacing: 6) {
                        Text("更新于 \(Date(timeIntervalSince1970: stamp).formatted(date: .abbreviated, time: .shortened)) · Antigravity CLI")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        if stale {
                            Text("已过时")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.orange)
                        }
                    }
                }
            } else if store.antigravityRefreshing && store.antigravity == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在查询 Antigravity…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(store.antigravity?.reason ?? store.antigravityMessage ?? "未检测到 Antigravity CLI")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("安装 Antigravity CLI (agy) 后自动查询模型额度")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private func groupView(_ group: AntigravityModel.Group, mode: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(group.label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            if let primary = group.buckets.first {
                QuotaGauge(label: primary.label, mode: mode, amount: primary.amount,
                           fraction: primary.amount / 100, format: .percent, animate: animateBar)
                    .id(store.antigravityQuotaRevision)
                if let reset = primary.resetText {
                    Text(reset)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }
            ForEach(Array(group.buckets.dropFirst())) { bucket in
                HStack(spacing: 8) {
                    Text(periodLabel(bucket.label))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    if let reset = bucket.resetText {
                        Text(reset)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text("\(mode) \(Int(bucket.amount.rounded()))%")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var loginCommand: String {
        Self.loginCommand(cli: store.settings.preferences.antigravity_cli)
    }

    static func loginCommand(cli: String) -> String {
        let configured = cli.trimmingCharacters(in: .whitespacesAndNewlines)
        let binary = configured.isEmpty ? "agy" : TerminalCommand.quote((configured as NSString).expandingTildeInPath)
        return "\(binary) acp --login; echo '登录完成，可关闭此窗口'"
    }
}

func dollars(_ value: Double) -> String {
    String(format: "$%.2f", value)
}

// MARK: - Glass bar

private func periodLabel(_ label: String) -> String {
    guard label.hasSuffix("额度"), label.count > 2 else { return label }
    return String(label.dropLast(2)).trimmingCharacters(in: .whitespaces)
}

private struct QuotaGauge: View {
    enum Format { case percent, dollars }
    let label: String
    let mode: String
    let amount: Double
    let fraction: Double
    let format: Format
    let animate: Bool
    private func number(_ value: Double) -> String {
        format == .percent ? "\(Int(value.rounded()))%" : dollars(value)
    }

    var body: some View {
        UsageCountUp(animate: animate) { gauge(progress: $0) }
    }

    private func gauge(progress: Double) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(periodLabel(label)).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(mode).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    Text(number(amount * progress))
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .accessibilityLabel(number(amount))
                }
            }
            GlassProgressBar(fraction: max(0, min(1, fraction)) * progress)
                .frame(height: 9)
        }
    }
}

private struct GlassProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule()
                    .fill(LinearGradient(
                        colors: [Color.primary.opacity(0.78), Color.primary.opacity(0.46)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ))
                    .frame(width: max(0, geometry.size.width * fraction))
            }
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        }
    }
}

final class ChartAnimator: ObservableObject {
    @Published var shown = false
}

private struct ChartPlotBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

final class DayHoverState: ObservableObject {
    @Published private(set) var index: Int?

    func update(point: CGPoint?, plot: CGRect, count: Int) {
        guard let point, plot.width > 0, count > 0, plot.contains(point) else {
            clear()
            return
        }
        let column = min(count - 1, Int((point.x - plot.minX) / plot.width * CGFloat(count)))
        if index != column { index = column }
    }

    func clear() {
        if index != nil { index = nil }
    }
}

struct UsageChartCard: View {
    let days: [UIModel.Day]
    var models: ModelBreakdown?
    @ObservedObject var hover: DayHoverState
    @StateObject private var animator = ChartAnimator()

    var body: some View {
        let peak = max(days.map(\.tokens).max() ?? 0, 1)
        let total = days.reduce(0) { $0 + $1.tokens }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(days.contains { $0.available != nil } ? "近 7 日账户用量" : "近 7 日本机用量")
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
                if let index = hover.index, days.indices.contains(index) {
                    Text(days[index].date)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text(days.contains(where: { $0.available == false })
                         ? "有记录 \(days.filter { $0.available != false }.count) 天 · \(compactTokens(total))"
                         : "共 \(compactTokens(total))")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
            }
            if let index = hover.index, days.indices.contains(index) {
                let day = days[index]
                Text(dayDetail(day))
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else if let models, !models.models.isEmpty {
                Text(modelBreakdown)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                Text(days.contains { $0.available == false }
                     ? "账户接口缺少部分日期；— 表示未返回，不代表 0"
                     : "悬停柱子查看当天用量")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 0), count: max(1, days.count)), spacing: 0) {
                ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                    let ratio = CGFloat(day.tokens) / CGFloat(peak)
                    let active = hover.index == index
                    let isToday = hover.index == nil && day.date == days.last?.date
                    let target = max(4, ratio * 56) + (active ? 5 : 0)
                    VStack(spacing: 4) {
                        Text(day.text)
                            .font(.system(size: 8, weight: active || isToday ? .semibold : .regular))
                            .foregroundStyle(active || isToday ? .primary : .secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .frame(height: 10)
                            .opacity(animator.shown ? 1 : 0)
                            .animation(.easeOut(duration: 0.18).delay(Double(index) * 0.035 + 0.12),
                                       value: animator.shown)
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(LinearGradient(
                                    colors: [Color.primary.opacity(active ? 0.88 : isToday ? 0.72 : 0.40),
                                             Color.primary.opacity(active ? 0.42 : isToday ? 0.26 : 0.12)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ))
                                .frame(height: animator.shown ? target : 1)
                                .opacity(day.available == false ? 0 : 1)
                                .animation(.interpolatingSpring(stiffness: 210, damping: 13)
                                    .delay(Double(index) * 0.035),
                                    value: animator.shown)
                                .animation(.spring(response: 0.30, dampingFraction: 0.68),
                                    value: hover.index)
                        }
                        .frame(height: 56, alignment: .bottom)
                        Text(day.date)
                            .font(.system(size: 8, weight: active || isToday ? .medium : .regular))
                            .foregroundStyle(active || isToday ? .secondary : .tertiary)
                            .frame(height: 10)
                            .opacity(animator.shown ? 1 : 0)
                            .animation(.easeOut(duration: 0.18).delay(Double(index) * 0.035 + 0.12),
                                       value: animator.shown)
                    }
                    .padding(.horizontal, 3)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? Color.primary.opacity(0.06)
                              : isToday ? Color.primary.opacity(0.03) : Color.clear))
                    .contentShape(Rectangle())
                    .padding(.horizontal, 1.5)
                }
            }
            .anchorPreference(key: ChartPlotBounds.self, value: .bounds) { $0 }
        }
        .onAppear {
            animator.shown = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                animator.shown = true
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(VisualEffectView())
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
    }

    private func dayDetail(_ day: UIModel.Day) -> String {
        if day.available == false { return "账户接口未返回当天用量" }
        if let input = day.inputTokens, let output = day.outputTokens {
            return "输入 \(compactTokens(input)) · 输出 \(compactTokens(output)) · 总计 \(day.text)"
        }
        return "总计 \(day.text) tokens · 接口未提供输入 / 输出拆分"
    }

    /// One line so the panel keeps its height: the two largest models.
    private var modelBreakdown: String {
        guard let models else { return "" }
        let top = models.models.prefix(2).map { entry in
            "\(shortModelName(entry.id)) \(Int((entry.share ?? 0).rounded()))%"
        }
        var text = "\(models.days)日模型 " + top.joined(separator: " · ")
        if models.models.count > top.count { text += " · 等 \(models.models.count) 个" }
        return text
    }

    private func shortModelName(_ id: String) -> String {
        id.count > 14 ? String(id.prefix(13)) + "…" : id
    }

}

func compactTokens(_ value: Int) -> String {
    if value >= 1_000_000_000 { return String(format: "%.1fB", Double(value) / 1_000_000_000) }
    if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
    if value >= 1_000 { return String(format: "%.1fk", Double(value) / 1_000) }
    return "\(value)"
}

struct Sparkline: View {
    let days: [UIModel.Day]
    @StateObject private var animator = ChartAnimator()

    var body: some View {
        let peak = max(days.map(\.tokens).max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                let ratio = CGFloat(day.tokens) / CGFloat(peak)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(LinearGradient(
                        colors: [Color.primary.opacity(day.date == days.last?.date ? 0.72 : 0.45),
                                 Color.primary.opacity(0.16)],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
                    .frame(width: 6, height: animator.shown ? max(2, ratio * 20) : 1)
                    .opacity(day.available == false ? 0 : 1)
                    .accessibilityLabel(day.available == false ? "\(day.date)：账户接口未返回用量" : "\(day.date)：\(day.text) tokens")
                    .animation(.interpolatingSpring(stiffness: 240, damping: 14)
                        .delay(Double(index) * 0.03),
                        value: animator.shown)
            }
        }
        .frame(height: 20, alignment: .bottom)
        .onAppear {
            animator.shown = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                animator.shown = true
            }
        }
    }
}

// MARK: - Shared views

final class HoverState: ObservableObject {
    @Published var hovering: Bool

    init(hovering: Bool = false) {
        self.hovering = hovering
    }
}

struct FooterButton: View {
    let icon: String
    let title: String
    let action: () -> Void
    @StateObject private var state = HoverState()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(state.hovering ? Color.primary.opacity(0.07) : Color.clear))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { state.hovering = $0 }
    }
}

struct VisualEffectView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

// MARK: - Offscreen preview (development only)

#if DEBUG

@MainActor
enum Preview {
    static let sampleOpenCode = OpenCodeModel(
        available: true,
        reason: nil,
        days: 7,
        display: "remaining",
        workspace: "Team",
        usageUrl: nil,
        goMeters: [
            .init(key: "rolling", label: "5 小时额度", used: 42, remaining: 58, amount: 58,
                  limited: false, resetsAt: nil, resetText: "3小时12分后重置", resetClock: nil),
            .init(key: "weekly", label: "每周额度", used: 20, remaining: 80, amount: 80,
                  limited: false, resetsAt: nil, resetText: nil, resetClock: nil),
            .init(key: "monthly", label: "每月额度", used: 8, remaining: 92, amount: 92,
                  limited: false, resetsAt: nil, resetText: nil, resetClock: nil),
        ],
        budgets: [],
        stats: .init(
            tokens: .init(input: 1_500_000, output: 250_000, reasoning: 0,
                          cacheRead: 100_000, cacheWrite: 0),
            total: 1_850_000, totalText: "1.9M", inputText: "1.5M", outputText: "250k",
            cost: 12.34, sessions: 12, activeDays: 5, streak: 3,
            activity: [
                .init(date: "10-19", steps: 12, level: 1),
                .init(date: "10-20", steps: 48, level: 4),
                .init(date: "10-21", steps: 20, level: 2),
                .init(date: "10-22", steps: 36, level: 3),
                .init(date: "10-23", steps: 8, level: 1),
                .init(date: "10-24", steps: 4, level: 0),
                .init(date: "10-25", steps: 16, level: 1),
            ],
            todayText: "120k",
            history: (0..<7).map { index in
                let tokens = [80_000, 240_000, 100_000, 180_000, 40_000, 20_000, 120_000][index]
                return UIModel.Day(date: "10-\(19 + index)", tokens: tokens,
                                   inputTokens: tokens * 4 / 5, outputTokens: tokens / 5,
                                   text: compactTokens(tokens))
            }
        ),
        updated: Date().timeIntervalSince1970,
        error: nil
    )

    static func captureWhenReady(store: UsageStore, attempts: Int) {
        guard attempts > 0 else { return }
        if store.model == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                captureWhenReady(store: store, attempts: attempts - 1)
            }
            return
        }
        capture(store: store)
    }

    static func captureChartWhenReady(store: UsageStore, attempts: Int) {
        guard attempts > 0 else { return }
        if store.model == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                captureChartWhenReady(store: store, attempts: attempts - 1)
            }
            return
        }
        captureChart(store: store)
    }

    static func captureChart(store: UsageStore) {
        guard let days = store.model?.history, days.count > 1 else {
            NSApp.terminate(nil)
            return
        }
        let state = ChartPanelState()
        state.days = days
        let hosting = NSHostingView(rootView: ChartPanelView(state: state) { _ in })
        hosting.frame = NSRect(origin: .zero, size: UsageChartPanel.size)
        let window = NSWindow(contentRect: hosting.frame,
                              styleMask: [.borderless],
                              backing: .buffered,
                              defer: false)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -2000, y: -2000))
        window.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            hosting.layoutSubtreeIfNeeded()
            if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: "/tmp/codex-chart.png"))
            }
            window.orderOut(nil)
            NSApp.terminate(nil)
        }
    }

    static func capture(store: UsageStore) {
        var sample = sampleOpenCode
        sample.metrics = store.settings.catalog.filter { $0.provider == "opencode" }.map { definition in
            var metric = definition
            metric.used = sampleOpenCode.goMeters?.first { $0.key == metric.meter }?.used
            metric.updated = sampleOpenCode.updated
            return metric
        }
        store.opencode = sample
        let readings = (store.model?.metrics ?? []) + (sample.metrics ?? [])
        let values = StatusIcon.values(selected: store.settings.catalog.filter { !$0.automatic }.map(\.id),
                                       catalog: store.settings.catalog, readings: readings, staleMinutes: store.settings.staleMinutes)
        let icon = StatusIcon.make(values: values, icon: store.model?.icon)
        let canvas = NSImage(size: NSSize(width: icon.size.width + 32, height: 54))
        canvas.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: canvas.size).fill()
        icon.draw(at: NSPoint(x: 16, y: 16), from: .zero, operation: .sourceOver, fraction: 1)
        canvas.unlockFocus()
        if let data = canvas.tiffRepresentation, let rep = NSBitmapImageRep(data: data) {
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: "/tmp/codex-menu-bar.png"))
        }
        let hosting = NSHostingView(rootView: PopoverView(store: store, openID: UUID(), animateBar: false))
        hosting.frame = NSRect(x: 0, y: 0, width: 330, height: 540)
        let window = NSWindow(contentRect: hosting.frame,
                              styleMask: [.borderless],
                              backing: .buffered,
                              defer: false)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -2000, y: -2000))
        window.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            hosting.layoutSubtreeIfNeeded()
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                NSApp.terminate(nil)
                return
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: "/tmp/codex-popover.png"))
            window.orderOut(nil)
            NSApp.terminate(nil)
        }
    }
}

#endif

// MARK: - Entry point

private let hoverLogger = Logger(subsystem: "local.codexusage.menubar", category: "Hover")

func hoverLog(_ line: String) {
    hoverLogger.debug("\(line, privacy: .public)")
}

@main
struct CodexUsageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}
