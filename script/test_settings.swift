import AppKit
import Foundation

func hoverLog(_ line: String) {}

@main
enum SettingsTests {
    @MainActor static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let script = root.appendingPathComponent("codex_usage.py")
        let payload = try SettingsPayload.load(script: script, defaults: true)
        let defaults = try pythonOutput(script: script, arguments: ["--get-settings", "--defaults"])
        let pythonDefaults = try JSONSerialization.jsonObject(with: defaults) as! [String: Any]
        let swiftDefaults = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Preferences())) as! [String: Any]
        assert(Set(pythonDefaults.keys) == Set(swiftDefaults.keys), "Swift/Python settings keys differ")
        assert(NSDictionary(dictionary: pythonDefaults).isEqual(to: swiftDefaults), "Swift/Python defaults differ")

        let unknown = MetricID(provider: "future", meter: "daily")
        var saved = payload.settings
        saved.menu_bar_items.append(unknown)
        var stored = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as! [String: Any]
        stored["future_setting"] = ["keep": true]
        let decoded = try Preferences.decode(JSONSerialization.data(withJSONObject: stored))
        assert(decoded.menu_bar_items.contains(unknown))
        var draft = decoded
        draft.value_size = 14
        let patch = try JSONSerialization.jsonObject(with: draft.changes(from: decoded)) as! [String: Any]
        assert(Set(patch.keys) == ["value_size"] && patch["value_size"] as? Int == 14)
        let unchanged = try decoded.changes(from: decoded)
        assert(unchanged == Data("{}".utf8))
        draft.display = "used"
        assert(draft.displayMode(for: payload.metrics[0]) == "used")
        assert(draft.displayMode(for: payload.metrics.last!) == "remaining")
        var restored = payload.settings
        restored.useAvailableWindow(["secondary"])
        assert(restored.window == "secondary")
        restored.window = "primary"
        restored.useAvailableWindow([])
        assert(restored.window == "primary")

        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let keyFile = DeepSeekKeyFile(url: temporary.appendingPathComponent("deepseek.key"))
        let absent = try keyFile.read()
        assert(absent == nil)
        for fixture in ["test-key-one", "test-key-two"] {
            try keyFile.save(Data(fixture.utf8))
            let stored = try keyFile.read()
            let attributes = try FileManager.default.attributesOfItem(atPath: keyFile.url.path)
            assert(stored == Data(fixture.utf8) && attributes[.posixPermissions] as? Int == 0o600)
        }
        do {
            try keyFile.save(Data("legacy-fixture".utf8), replacing: false)
            assertionFailure("Migration must not replace an existing key")
        } catch {
            let preserved = try keyFile.read()
            assert(preserved == Data("test-key-two".utf8))
        }
        try keyFile.save(nil)
        try keyFile.save(nil)
        let removed = try keyFile.read()
        assert(removed == nil)
        try FileManager.default.createDirectory(at: keyFile.url, withIntermediateDirectories: true)
        let sentinel = keyFile.url.appendingPathComponent("keep")
        try Data().write(to: sentinel)
        do {
            try keyFile.save(nil)
            assertionFailure("Removing a key must not delete a directory")
        } catch {
            assert(FileManager.default.fileExists(atPath: sentinel.path))
        }
        let file = temporary.appendingPathComponent("settings.json")
        try defaults.write(to: file, options: .atomic)
        let settings = AppSettings(file: file, load: {
            let prefs = try Preferences.decode(Data(contentsOf: file))
            var catalog = payload.metrics
            for i in catalog.indices { catalog[i].display = prefs.displayMode(for: catalog[i]) }
            return SettingsPayload(settings: prefs, metrics: catalog)
        })
        var refreshes = 0
        settings.onChange = { refreshes += 1 }
        var changed = payload.settings
        changed.display = "used"
        changed.stale_minutes = 60
        changed.menu_bar_items = [unknown]
        try JSONEncoder().encode(changed).write(to: file, options: .atomic)
        assert(settings.reloadIfChanged())
        assert(settings.staleMinutes == 60 && settings.menuBarItems == [unknown])
        assert(!settings.reloadIfChanged() && refreshes == 1)
        try Data("invalid".utf8).write(to: file, options: .atomic)
        assert(!settings.reloadIfChanged() && refreshes == 1 && settings.staleMinutes == 60)
        try JSONEncoder().encode(payload.settings).write(to: file, options: .atomic)
        assert(settings.reloadIfChanged() && refreshes == 2 && settings.staleMinutes == 15)

        // Change settings while a quota subprocess is still producing its old response.
        let fixture = temporary.appendingPathComponent("quota.py")
        try """
        import json, pathlib, sys, time
        root = pathlib.Path(__file__).parent
        value = json.loads((root / 'settings.json').read_text())['opencode_display']
        if value == 'remaining':
            (root / 'started').touch()
            for _ in range(500):
                if (root / 'release').exists(): break
                time.sleep(0.01)
        print(' ' * 200000 + json.dumps({'available': True, 'display': value}))
        """.write(to: fixture, atomically: true, encoding: .utf8)
        var sourcePrefs = payload.settings
        sourcePrefs.show_codex = false
        sourcePrefs.show_opencode = true
        sourcePrefs.menu_bar_items = [.init(provider: "opencode", meter: "weekly")]
        try JSONEncoder().encode(sourcePrefs).write(to: file)
        assert(settings.reloadIfChanged())
        let usage = UsageStore(settings: settings, script: fixture)
        func waitFor(_ condition: () -> Bool) -> Bool {
            let end = Date(timeIntervalSinceNow: 5)
            while !condition() && Date() < end {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            }
            return condition()
        }
        usage.refresh()
        assert(waitFor { FileManager.default.fileExists(atPath: temporary.appendingPathComponent("started").path) })
        sourcePrefs.opencode_display = "used"
        try JSONEncoder().encode(sourcePrefs).write(to: file)
        assert(settings.reloadIfChanged())
        try Data().write(to: temporary.appendingPathComponent("release"))
        assert(waitFor { usage.opencode?.display == "used" })
        assert(usage.model == nil && usage.openCodeQuotaRevision == 1)

        usage.claude = try JSONDecoder().decode(ClaudeReport.self, from: Data("""
        {"connected":true,"updated":2000,"windows":[{"key":"seven_day","used":31.5,"reset":9000}]}
        """.utf8))
        let claudeMenu = StatusIcon.values(selected: usage.claudeMetrics.map(\.id), catalog: settings.catalog,
                                          readings: usage.claudeMetrics, staleMinutes: 15, now: 2000)
        assert(claudeMenu.map(\.value) == ["—", "69%"])
        assert(usage.claude?.windows.first?.amount(display: "used") == 31.5)
        assert(AppLinks.usageURL(showCodex: false, openCodeURL: nil, showOpenCode: false, showClaude: true).host == "claude.ai")

        var metrics = payload.metrics
        for index in metrics.indices { metrics[index].used = 18; metrics[index].updated = 1000 }
        let values = StatusIcon.values(selected: metrics.map(\.id), catalog: metrics, readings: metrics,
                                       staleMinutes: 60, now: 3000)
        assert(values.allSatisfy { $0.value == "82%" && !$0.stale })
        let stale = StatusIcon.values(selected: metrics.map(\.id), catalog: metrics, readings: metrics,
                                      staleMinutes: 15, now: 3000)
        assert(stale.allSatisfy { $0.value == "82%!" && $0.stale })
        metrics[0].display = "used"
        let mixed = StatusIcon.values(selected: metrics.map(\.id), catalog: metrics, readings: metrics,
                                      staleMinutes: 60, now: 3000)
        assert(mixed[0].value == "18%" && mixed.last!.value == "82%")
        let missing = StatusIcon.values(selected: [unknown], catalog: metrics, readings: [], staleMinutes: 15)
        assert(missing[0].value == "—")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let future = try decoder.decode(MenuBarMetric.self, from: Data("""
        {"provider":"future","meter":"daily","label":"新指标","short_label":"新", "automatic":false,
         "display_key":"future_display", "display":"used", "used":20}
        """.utf8))
        assert(StatusIcon.values(selected: [unknown], catalog: [future], readings: [future], staleMinutes: 15)[0].value == "20%")

        assert(AppLinks.usageURL(showCodex: false, openCodeURL: nil).host == "opencode.ai")
        assert(AppLinks.usageURL(showCodex: false, openCodeURL: "file:///tmp/test").scheme == "https")
        assert(AppLinks.usageURL(showCodex: true, openCodeURL: nil).host == "chatgpt.com")
        assert(AppLinks.usageURL(showCodex: false, openCodeURL: nil, showOpenCode: false).host == "platform.deepseek.com")
        let balance = try decoder.decode(DeepSeekBalance.self, from: Data("""
        {"is_available":false,"balance_infos":[{"currency":"CNY","total_balance":"0.00","granted_balance":"0","topped_up_balance":"0"}]}
        """.utf8))
        assert(balance.isAvailable == false && balance.balanceInfos?.first?.totalBalance == "0.00")
        let sibling = temporary.appendingPathComponent("Codex Usage Settings.app")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        assert(AppLinks.settingsURL(beside: temporary.appendingPathComponent("Codex Usage.app"))?.path == sibling.path)
        let delegate = AppDelegate()
        delegate.schedule(minutes: 5)
        let timer = delegate.refreshTimer
        delegate.schedule(minutes: 5)
        assert(delegate.refreshTimer === timer)
        delegate.schedule(minutes: 2)
        assert(delegate.refreshTimer !== timer && delegate.refreshTimer?.timeInterval == 120)
        delegate.refreshTimer?.invalidate()
        print("Settings parity, preservation, single refresh, runtime metrics, stale thresholds and app links passed.")
    }
}
