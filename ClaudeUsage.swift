import Foundation

struct ClaudeReport: Decodable {
    struct Window: Decodable, Identifiable {
        let key: String
        let used: Double
        let reset: Double?
        var id: String { key }
        var label: String { key == "five_hour" ? "5 小时额度" : "每周额度" }
        func amount(display: String) -> Double { display == "used" ? used : 100 - used }
    }

    let connected: Bool
    let windows: [Window]
    let updated: Double?
    let error: String?

    var statusText: String {
        if let error { return error }
        if !connected { return "在设置中连接 Claude Code 状态栏" }
        return "等待 Claude Code 返回订阅额度"
    }

    static func load(_ action: String = "read") async -> Self {
        await Task.detached(priority: .utility) {
            let script = SettingsPayload.script.deletingLastPathComponent().appendingPathComponent("claude_usage.py")
            do {
                return try JSONDecoder().decode(Self.self, from: pythonOutput(script: script, arguments: [action]))
            } catch {
                return Self(connected: false, windows: [], updated: nil, error: "无法读取 Claude Code 额度")
            }
        }.value
    }
}
