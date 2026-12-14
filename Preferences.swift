import Foundation

struct Preferences: Codable, Equatable {
    var enabled_sources = ["codex"]
    var refresh_minutes = 5
    var window = "primary"
    var display = "remaining"
    var show_tokens = true
    var show_countdown = true
    var label_size = 7
    var value_size = 12
    var weight = "regular"
    var width = 30
    var value_offset = 0
    var stale_minutes = 15
    var low_quota_warning = false
    var low_quota_threshold = 20
    var show_codex = true
    var codex_show_quota = true
    var codex_show_primary = true
    var codex_show_secondary = true
    var show_claude = false
    var claude_display = "remaining"
    var show_antigravity = false
    var antigravity_show_gemini = true
    var antigravity_show_3p = true
    var antigravity_show_5h = true
    var antigravity_show_weekly = true
    var antigravity_cli = ""
    var auto_check_updates = true
    var skipped_version = ""
    var show_deepseek = false
    var deepseek_show_breakdown = true
    var show_opencode = false
    var opencode_display = "remaining"
    var opencode_days = 7
    var opencode_show_go = true
    var opencode_show_rolling = true
    var opencode_show_weekly = true
    var opencode_show_monthly = true
    var opencode_show_stats = true
    var opencode_show_cost = true
    var opencode_cli = ""
    var menu_bar_items: [MetricID] = [.init(provider: "codex", meter: "auto")]

    var needsOpenCode: Bool { show_opencode || menu_bar_items.contains { $0.provider == "opencode" } }
    var needsDeepSeek: Bool { show_deepseek || menu_bar_items.contains { $0.provider == "deepseek" } }
    var needsAntigravity: Bool { show_antigravity || menu_bar_items.contains { $0.provider == "antigravity" } }

    static func decode(_ data: Data) throws -> Self {
        try JSONDecoder().decode(Self.self, from: data)
    }

    func displayMode(for metric: MenuBarMetric) -> String {
        if ["codex", "opencode", "claude", "antigravity"].contains(metric.provider) { return display }
        let object = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(self))) as? [String: Any]
        return object?[metric.displayKey] as? String ?? metric.display
    }

    mutating func syncSharedSettings() {
        opencode_display = display
        claude_display = display
        opencode_show_stats = show_tokens
    }

    func needsQuery(comparedTo old: Self, provider: String) -> Bool {
        let selected = Set(menu_bar_items.map(\.provider))
        let oldSelected = Set(old.menu_bar_items.map(\.provider))
        switch provider {
        case "codex":
            return (show_codex && !old.show_codex) || (selected.contains(provider) && !oldSelected.contains(provider))
                || (show_tokens && !old.show_tokens)
        case "opencode":
            return (show_opencode && !old.show_opencode) || (selected.contains(provider) && !oldSelected.contains(provider))
                || opencode_cli != old.opencode_cli
                || (show_tokens && (!old.show_tokens || opencode_days != old.opencode_days))
        case "claude":
            return (show_claude && !old.show_claude) || (selected.contains(provider) && !oldSelected.contains(provider))
        case "antigravity":
            return needsAntigravity && (!old.needsAntigravity || antigravity_cli != old.antigravity_cli)
        case "deepseek": return needsDeepSeek && !old.needsDeepSeek
        default: return false
        }
    }

    func changes(from saved: Self) throws -> Data {
        let current = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as! [String: NSObject]
        let previous = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as! [String: NSObject]
        return try JSONSerialization.data(withJSONObject: current.filter { key, value in
            !value.isEqual(previous[key])
        })
    }

    mutating func useAvailableWindow(_ available: Set<String>) {
        if !available.isEmpty && !available.contains(window) {
            window = available.contains("primary") ? "primary" : "secondary"
        }
    }
}

func pythonOutput(script: URL, arguments: [String], input: Data? = nil,
                  timeout: TimeInterval = 45, onLine: ((Data) -> Void)? = nil) throws -> Data {
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = [script.path] + arguments
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let stdin = input.map { _ in Pipe() }
    process.standardInput = stdin
    try process.run()
    let deadline = DispatchWorkItem { [weak process] in
        if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
    defer { deadline.cancel() }
    if let input, let stdin {
        defer { try? stdin.fileHandleForWriting.close() }
        try stdin.fileHandleForWriting.write(contentsOf: input)
    }
    var data = Data()
    if let onLine {
        var buffer = Data()
        while true {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 10) {
                if newline != buffer.startIndex {
                    data = Data(buffer[..<newline])
                    onLine(data)
                }
                buffer.removeSubrange(...newline)
            }
        }
        if !buffer.isEmpty { data = buffer }
    } else {
        data = output.fileHandleForReading.readDataToEndOfFile()
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
    return data
}

struct SettingsPayload {
    var settings: Preferences
    var metrics: [MenuBarMetric]

    static let script = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/CodexUsage/codex_usage.py")

    static func load(script: URL = script, defaults: Bool = false) throws -> Self {
        let data = try pythonOutput(script: script, arguments: ["--get-settings", "--catalog"] + (defaults ? ["--defaults"] : []), timeout: 10)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let settingsObject = object["settings"], let metricObjects = object["metrics"]
        else { throw CocoaError(.fileReadCorruptFile) }
        let settings = try Preferences.decode(JSONSerialization.data(withJSONObject: settingsObject))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let metrics = try decoder.decode([MenuBarMetric].self, from: JSONSerialization.data(withJSONObject: metricObjects))
        return Self(settings: settings, metrics: metrics)
    }
}
