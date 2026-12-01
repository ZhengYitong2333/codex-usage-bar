import AppKit
import Foundation

func hoverLog(_ line: String) {}

actor SaveRecorder {
    var writes: [Data] = []
    var fail = false
    func setFailure(_ value: Bool) { fail = value }
    func write(_ data: Data) async throws {
        try await Task.sleep(nanoseconds: 60_000_000)
        if fail { throw CocoaError(.fileWriteNoPermission) }
        writes.append(data)
    }
}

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
        assert(draft.displayMode(for: payload.metrics.last!) == "used")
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
        value = json.loads((root / 'settings.json').read_text())['display']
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
        // A complete quota line must reach the UI while daily usage is still blocked.
        let streamFixture = temporary.appendingPathComponent("stream.py")
        let streamModel = temporary.appendingPathComponent("stream-model.json")
        try Data("""
        {"tooltip":"Codex", "icon_value":"80%", "stale":false,
         "displayed_key":"primary", "headline":{"label":"5 小时额度","mode":"剩余","amount":80,"used":20,"remaining":80},
         "windows":[{"key":"primary","label":"5 小时额度","available":true,"used":20,"remaining":80,"amount":80}],
         "low_quota":[],"tokens":{"text":"37","raw":37},"history":[],"updated":"now",
         "source":"Codex 查询接口","mode":"剩余","show_codex":true,"show_open_code":false,"quota_updated":2000}
        """.utf8).write(to: streamModel)
        try """
        import json, pathlib, time
        root = pathlib.Path(__file__).parent
        model = json.loads((root / 'stream-model.json').read_text())
        model['tokens'] = None
        print(json.dumps(model), flush=True)
        for _ in range(500):
            if (root / 'stream-release').exists(): break
            time.sleep(0.01)
        model['tokens'] = {'text': '75', 'raw': 75}
        print(json.dumps(model), flush=True)
        """.write(to: streamFixture, atomically: true, encoding: .utf8)
        let streamSettings = AppSettings(file: temporary.appendingPathComponent("stream-settings.json"), load: { payload })
        let streamed = UsageStore(settings: streamSettings, script: streamFixture)
        let streamDecoder = JSONDecoder()
        streamDecoder.keyDecodingStrategy = .convertFromSnakeCase
        streamed.model = try streamDecoder.decode(UIModel.self, from: Data(contentsOf: streamModel))
        streamed.refresh()
        assert(waitFor { streamed.codexQuotaRevision == 1 })
        assert(streamed.refreshing && streamed.model?.tokens?.raw == 37,
               "Quota must publish before usage finishes and retain the previous daily usage")
        try Data().write(to: temporary.appendingPathComponent("stream-release"))
        assert(waitFor { !streamed.refreshing })
        assert(streamed.model?.tokens?.raw == 75 && streamed.codexQuotaRevision == 1,
               "The completed usage must update without replaying the quota animation")

        var autosaveDone = false
        Task { @MainActor in
            let recorder = SaveRecorder()
            var notifications = 0
            let editor = SettingsStore(payload: payload, rememberSelection: false, delay: 20_000_000,
                                       persist: { try await recorder.write($0) }, notify: { notifications += 1 })
            editor.draft.label_size = 8
            editor.draft.label_size = 9
            editor.draft.value_size = 14
            try! await Task.sleep(nanoseconds: 180_000_000)
            let firstWrites = await recorder.writes
            assert(firstWrites.count == 1 && !editor.hasEdits && notifications == 1)
            editor.draft.width = 32
            editor.save()
            assert(editor.busy)
            editor.draft.width = 40
            editor.draft.value_size = 15
            let flushed = await editor.flush()
            assert(flushed && editor.saved.width == 40 && editor.saved.value_size == 15)
            let serialWrites = await recorder.writes
            assert(serialWrites.count == 3 && notifications == 3)
            await recorder.setFailure(true)
            editor.draft.display = "used"
            let failedFlush = await editor.flush()
            assert(!failedFlush && editor.failed && editor.draft.display == "used" && editor.saved.display == "remaining")
            assert(editor.draft.opencode_display == "used" && editor.draft.claude_display == "used")
            await recorder.setFailure(false)
            let retried = await editor.flush()
            assert(retried && !editor.failed && notifications == 4)
            editor.addSource(.openCode)
            let opencode = payload.metrics.first { $0.provider == "opencode" }!
            editor.selectMetric(opencode, enabled: true)
            assert(editor.removalReason(.codex) == nil)
            editor.moveMetric(opencode.id, by: -1)
            assert(editor.draft.menu_bar_items.first == opencode.id)
            editor.removeSource(.codex)
            assert(editor.sources == [.openCode] && editor.draft.menu_bar_items == [opencode.id])
            assert(editor.removalReason(.openCode) != nil)
            assert(editor.draft.show_opencode && !editor.draft.show_codex)
            editor.draft.refresh_minutes = 30
            editor.draft.label_size = 10
            editor.draft.opencode_cli = "/example/opencode"
            editor.applyDefaults(payload.settings, appearance: true)
            assert(editor.draft.label_size == 7 && editor.draft.refresh_minutes == 30 && editor.draft.display == "used")
            assert(editor.draft.enabled_sources == ["opencode"] && editor.draft.menu_bar_items == [opencode.id])
            editor.draft.label_size = 9
            editor.applyDefaults(payload.settings, appearance: false)
            assert(editor.draft.label_size == 9 && editor.draft.refresh_minutes == 5 && editor.draft.display == "remaining")
            assert(editor.draft.opencode_cli == "/example/opencode" && editor.draft.enabled_sources == ["opencode"])
            let finalFlush = await editor.flush()
            assert(finalFlush)
            autosaveDone = true
        }
        assert(waitFor { autosaveDone }, "Autosave did not finish")

        var visual = payload.settings
        visual.label_size = 9; visual.width = 44; visual.refresh_minutes = 2
        visual.display = "used"; visual.show_countdown = false
        for provider in ["codex", "opencode", "claude", "deepseek", "antigravity"] {
            assert(!visual.needsQuery(comparedTo: payload.settings, provider: provider))
        }
        var warning = payload.settings
        warning.low_quota_warning = true
        assert(quotaIsLow(used: 85, updated: 1000, reset: 2000, preferences: warning, now: 1100))
        assert(!quotaIsLow(used: 85, updated: 100, reset: 2000, preferences: warning, now: 1100))
        assert(!quotaIsLow(used: 85, updated: 1000, reset: 1050, preferences: warning, now: 1100))
        assert(!quotaIsLow(used: nil, updated: 1000, reset: 2000, preferences: warning, now: 1100))
        assert(quotaResetText(4700, countdown: true, now: 1100).contains("1小时"))
        assert(quotaResetText(4700, countdown: false, now: 1100).hasPrefix("重置于"))
        usage.refresh()
        assert(waitFor { FileManager.default.fileExists(atPath: temporary.appendingPathComponent("started").path) })
        sourcePrefs.display = "used"
        try JSONEncoder().encode(sourcePrefs).write(to: file)
        assert(settings.reloadIfChanged())
        try Data().write(to: temporary.appendingPathComponent("release"))
        assert(waitFor { usage.opencode?.display == "used" })
        assert(usage.model == nil && usage.openCodeQuotaRevision == 1)
        var redraws = 0
        usage.onModel = { _ in redraws += 1 }
        sourcePrefs.label_size = 9
        try JSONEncoder().encode(sourcePrefs).write(to: file)
        assert(settings.reloadIfChanged())
        assert(redraws == 1 && !usage.opencodeRefreshing && !usage.refreshing,
               "Changing typography must redraw without querying providers")

        usage.claude = try JSONDecoder().decode(ClaudeReport.self, from: Data("""
        {"connected":true,"updated":2000,"windows":[{"key":"seven_day","used":31.5,"reset":9000}]}
        """.utf8))
        let claudeMenu = StatusIcon.values(selected: usage.claudeMetrics.map(\.id), catalog: settings.catalog,
                                          readings: usage.claudeMetrics, staleMinutes: 15, now: 2000)
        assert(claudeMenu.map(\.value) == ["—", "32%"])
        assert(usage.claude?.windows.first?.amount(display: "used") == 31.5)
        assert(AppLinks.usageURL(showCodex: false, openCodeURL: nil, showOpenCode: false, showClaude: true).host == "claude.ai")
        assert(AppLinks.usageURL(showCodex: false, openCodeURL: nil, showOpenCode: false, showAntigravity: true).host == "antigravity.google")

        // Execute the generated login command against a harmless CLI fixture.
        let loginCLI = temporary.appendingPathComponent("agy user's CLI")
        let loginOutput = temporary.appendingPathComponent("login-arguments")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$AGY_LOGIN_TEST_OUTPUT\"\n".write(to: loginCLI, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: loginCLI.path)
        let homeDepth = URL(fileURLWithPath: NSHomeDirectory()).pathComponents.filter { $0 != "/" }.count
        // The temporary directory is outside the home; traverse to it from a ~/ path.
        let tildeCLI = "~/" + String(repeating: "../", count: homeDepth) + loginCLI.path.dropFirst()
        for configured in [loginCLI.path, "  " + tildeCLI + "  "] {
            let command = AntigravityCard.loginCommand(cli: configured)
            let process = Process(), errors = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            process.environment = ProcessInfo.processInfo.environment.merging(["AGY_LOGIN_TEST_OUTPUT": loginOutput.path]) { _, new in new }
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errors
            try process.run()
            let stderr = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            assert(process.terminationStatus == 0 && stderr.isEmpty)
            let arguments = try String(contentsOf: loginOutput)
            assert(arguments == "acp\n--login\n")
        }
        assert(AntigravityCard.loginCommand(cli: "  ").hasPrefix("agy acp --login"))

        let agyDecoder = JSONDecoder()
        agyDecoder.keyDecodingStrategy = .convertFromSnakeCase
        var agy = try agyDecoder.decode(AntigravityModel.self, from: Data("""
        {"available":true,"display":"remaining","updated":2000,
         "groups":[
           {"key":"gemini","name":"Gemini Models","label":"Gemini 模型","buckets":[
             {"key":"gemini_5h","group_key":"gemini","group_label":"Gemini 模型","short_group":"Gemini","window":"5h","label":"5 小时额度","used":84,"remaining":16,"amount":16,"limited":false,"resets_at":5600},
             {"key":"gemini_weekly","group_key":"gemini","group_label":"Gemini 模型","short_group":"Gemini","window":"weekly","label":"每周额度","used":22,"remaining":78,"amount":78,"limited":false,"resets_at":90000}
           ]},
           {"key":"3p","name":"Claude and GPT models","label":"Claude / GPT","buckets":[
             {"key":"3p_5h","group_key":"3p","group_label":"Claude / GPT","short_group":"Claude/GPT","window":"5h","label":"5 小时额度","used":100,"remaining":0,"amount":0,"limited":true,"resets_at":7200}
           ]}
         ],
         "headline":{"key":"3p_5h","label":"Claude/GPT 5 小时额度","used":100,"remaining":0,"amount":0,"resets_at":7200},
         "metrics":[
           {"provider":"antigravity","meter":"auto","label":"Antigravity · Claude/GPT 5 小时额度","short_label":"AGY","automatic":true,"display_key":"display","display":"remaining","used":100,"updated":2000},
           {"provider":"antigravity","meter":"gemini_5h","label":"Antigravity · Gemini 5 小时额度","short_label":"AGY G5h","automatic":false,"display_key":"display","display":"remaining","used":84,"updated":2000}
         ]}
        """.utf8))
        var agyPrefs = payload.settings
        agyPrefs.display = "used"
        agyPrefs.antigravity_show_3p = false
        agyPrefs.antigravity_show_weekly = false
        agy.applyPreferences(agyPrefs)
        assert(agy.popupGroups(agyPrefs).map(\.key) == ["gemini"])
        assert(agy.popupGroups(agyPrefs).first?.buckets.map(\.key) == ["gemini_5h"])
        assert(agy.popupGroups(agyPrefs).first?.buckets.first?.amount == 84)
        var agyMenu = payload.settings
        assert(!agyMenu.needsAntigravity)
        let withoutAgy = agyMenu
        agyMenu.menu_bar_items.append(.init(provider: "antigravity", meter: "gemini_5h"))
        assert(agyMenu.needsAntigravity && agyMenu.needsQuery(comparedTo: withoutAgy, provider: "antigravity"))
        var agyCliChanged = agyMenu
        agyCliChanged.antigravity_cli = "/example/agy"
        assert(agyCliChanged.needsQuery(comparedTo: agyMenu, provider: "antigravity"))

        var updatePref = payload.settings
        updatePref.auto_check_updates = false
        updatePref.skipped_version = "2.2.0"
        for provider in ["codex", "opencode", "claude", "deepseek", "antigravity"] {
            assert(!updatePref.needsQuery(comparedTo: payload.settings, provider: provider))
        }
        let updateDecoder = JSONDecoder()
        updateDecoder.keyDecodingStrategy = .convertFromSnakeCase
        let updateInfo = try updateDecoder.decode(AppUpdateInfo.self, from: Data("""
        {"status":"update_available","current_version":"2.1.0","latest_version":"2.2.0",
         "release_name":"v2.2.0","release_notes":"修复与优化","release_url":"https://github.com/ZhengYitong2333/codex-usage-bar/releases/tag/v2.2.0",
         "asset_name":"codex-usage-bar-v2.2.0-macos.zip","asset_url":"https://github.com/ZhengYitong2333/codex-usage-bar/releases/download/v2.2.0/codex-usage-bar-v2.2.0-macos.zip",
         "asset_size":1048576,"sha256_url":"https://github.com/ZhengYitong2333/codex-usage-bar/releases/download/v2.2.0/codex-usage-bar-v2.2.0-macos.zip.sha256",
         "can_auto_install":true}
        """.utf8))
        assert(updateInfo.isUpdateAvailable && updateInfo.canAutoInstall && updateInfo.latestVersion == "2.2.0")

        var metrics = payload.metrics.filter { !$0.isBalance }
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
        let balanceDefinition = payload.metrics.first { $0.isBalance }!
        let balanceMetric = balance.menuMetric(balanceDefinition, updated: Date(timeIntervalSince1970: 1000))
        let balanceValue = StatusIcon.values(selected: [balanceDefinition.id], catalog: payload.metrics,
                                            readings: [balanceMetric], staleMinutes: 15, now: 2000)[0]
        assert(balanceValue.value == "¥0.00!" && balanceValue.stale)
        let currencies = try decoder.decode(DeepSeekBalance.self, from: Data("""
        {"balance_infos":[{"currency":"USD","total_balance":"8.20","granted_balance":"0","topped_up_balance":"8.20"},
                          {"currency":"CNY","total_balance":"42.135","granted_balance":"0","topped_up_balance":"42.135"}]}
        """.utf8))
        let multi = currencies.menuMetric(balanceDefinition, updated: nil)
        assert(multi.reading(used: nil, display: "used").value == "¥42.14")
        var menuOnly = Preferences()
        assert(!menuOnly.needsDeepSeek)
        let withoutBalance = menuOnly
        menuOnly.menu_bar_items.append(balanceDefinition.id)
        assert(menuOnly.needsDeepSeek && !menuOnly.show_deepseek)
        assert(menuOnly.needsQuery(comparedTo: withoutBalance, provider: "deepseek"))
        var cardAndMenu = menuOnly
        cardAndMenu.show_deepseek = true
        assert(!menuOnly.needsQuery(comparedTo: cardAndMenu, provider: "deepseek"))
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
