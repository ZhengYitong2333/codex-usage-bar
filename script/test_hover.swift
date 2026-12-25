import AppKit
import SwiftUI

func hoverLog(_ line: String) {}

@main
struct HoverTests {
    @MainActor static func main() throws {
        let cards = ProviderCardID.order(from: "codex,unknown,codex")
        assert(cards == [.codex, .opencode, .deepseek, .claude, .antigravity])
        var visibility = Preferences()
        visibility.show_deepseek = true
        assert(ProviderCardID.reordered(cards, moving: .deepseek, to: .codex, settings: visibility)
               == [.deepseek, .opencode, .codex, .claude, .antigravity])
        assert(ProviderCardID.reordered(cards, moving: .opencode, to: .codex, settings: visibility) == nil)
        assert(ProviderCardID.reordered(cards, moving: .codex, to: .codex, settings: visibility) == nil)
        var presence = ChartHoverPresence()
        assert(presence.shouldHide)
        presence.rowID = "old-popover-codex"
        presence.rowID = "new-popover-opencode"
        presence.leaveRow("old-popover-codex")
        assert(presence.rowID == "new-popover-opencode" && !presence.shouldHide)
        presence.panel = true
        presence.leaveRow("new-popover-opencode")
        assert(!presence.shouldHide)
        presence.panel = false
        assert(presence.shouldHide)

        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let popover = NSRect(x: 1000, y: 300, width: 320, height: 500)
        let anchor = NSRect(x: 1016, y: 550, width: 288, height: 33)
        let placement = chartPanelFrame(size: UsageChartPanel.size, anchor: anchor,
                                        popover: popover, visible: visible)
        assert(placement.maxY == anchor.maxY)
        assert(placement.maxX == popover.minX - 2)
        assert(!placement.intersects(popover))
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let days = (0..<7).map { UIModel.Day(date: "10-\(19+$0)", tokens: 10,
                                             inputTokens: 8, outputTokens: 2, text: "10") }
        let row = NSHostingView(rootView: UsageSummaryView(tokensText: "70", updated: "now", history: days))
        let rowWindow = window(row, size: NSSize(width: 288, height: 44))
        let chartState = ChartPanelState()
        chartState.days = days
        let chartWindow = UsageChartPanel(frame: NSRect(origin: NSPoint(x: -2400, y: -2000), size: UsageChartPanel.size),
                                          state: chartState) { _ in }
        assert(chartWindow.contentView is NSHostingView<ChartPanelView>)
        let chart = chartWindow.contentView!
        chartWindow.orderFront(nil)

        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        var payload = try SettingsPayload.load(script: root.appendingPathComponent("codex_usage.py"), defaults: true)
        payload.settings.show_opencode = true
        payload.settings.show_deepseek = true
        payload.settings.show_claude = true
        let settings = AppSettings(file: root.appendingPathComponent(".build/unused-settings-stamp"), initial: payload)
        let store = UsageStore(settings: settings)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let modelData = try Data(contentsOf: root.appendingPathComponent(".build/opencode-model-fixture.json"))
        let modelFixture = try decoder.decode(OpenCodeModel.self, from: modelData)
        assert(modelFixture.stats?.models?.map(\.share) == [65, 30, 5])
        assert(modelFixture.stats?.models?.first?.provider == "example")
        let names = modelFixture.stats!.models!.prefix(2).map { ModelBreakdown.shortName($0.id) }
        assert(names[0] != names[1] && names[0].hasSuffix("alpha") && names[1].hasSuffix("beta"))
        // Older installed helpers omit models; upgrading the app must still decode them.
        var legacy = try JSONSerialization.jsonObject(with: modelData) as! [String: Any]
        var legacyStats = legacy["stats"] as! [String: Any]
        legacyStats.removeValue(forKey: "models")
        legacy["stats"] = legacyStats
        let oldModel = try decoder.decode(OpenCodeModel.self, from: JSONSerialization.data(withJSONObject: legacy))
        assert(oldModel.stats?.models == nil)
        chartState.models = ModelBreakdown(days: modelFixture.days!, models: modelFixture.stats!.models!)
        var fixture = try decoder.decode(UIModel.self, from: Data(contentsOf: root.appendingPathComponent(".build/scroll-fixture.json")))
        var projected = fixture
        var changedPreferences = payload.settings
        changedPreferences.display = "used"
        changedPreferences.window = "secondary"
        projected.applyPreferences(changedPreferences)
        assert(projected.headline?.amount == 30 && projected.displayedKey == "secondary")
        assert(projected.metrics?.first(where: \.automatic)?.used == 30,
               "Automatic menu metric must follow the newly selected main quota without a fetch")
        var popupPrefs = payload.settings
        assert(projected.popupWindows(popupPrefs).map(\.key) == ["primary", "secondary"])
        popupPrefs.codex_show_primary = false
        assert(projected.popupWindows(popupPrefs).map(\.key) == ["secondary"])
        assert(projected.metrics?.first(where: \.automatic)?.used == 30)
        popupPrefs.codex_show_secondary = false
        assert(projected.popupWindows(popupPrefs).isEmpty)
        popupPrefs.codex_show_primary = true
        popupPrefs.codex_show_quota = false
        assert(projected.popupWindows(popupPrefs).isEmpty)
        store.model = fixture
        for mainKey in ["primary", "secondary"] {
            fixture.displayedKey = mainKey
            let otherKey = mainKey == "primary" ? "secondary" : "primary"
            let index = fixture.windows.firstIndex { $0.key == otherKey }!
            fixture.windows[index].available = true
            assert(fixture.detailWindows.map(\.key) == [otherKey])
            fixture.windows[index].available = false
            fixture.windows[index].status = "未提供"
            assert(fixture.detailWindows.isEmpty)
            fixture.windows[index].status = "待更新"
            assert(fixture.detailWindows.map(\.key) == [otherKey])
        }
        fixture.headline = nil
        assert(fixture.detailWindows.count == 2)

        store.opencode = Preview.sampleOpenCode
        var clean = store.model!
        clean.error = nil
        clean.history = days
        let sample = UsageStore(settings: AppSettings(file: root.appendingPathComponent(".build/unused"), initial: payload))
        sample.model = clean
        sample.opencode = Preview.sampleOpenCode
        sample.claude = ClaudeReport(connected: true, windows: [
            .init(key: "five_hour", used: 13, reset: Date().timeIntervalSince1970 + 3600),
            .init(key: "seven_day", used: 34, reset: Date().timeIntervalSince1970 + 7200)
        ], updated: Date().timeIntervalSince1970, error: nil)
        let normal = NSHostingView(rootView: PopoverView(store: sample, openID: UUID(), animateBar: false))
        let normalWindow = window(normal, size: NSSize(width: 320, height: 720))
        sample.antigravity = try decoder.decode(AntigravityModel.self, from: Data("""
        {"available":true,"display":"remaining","updated":2000,
         "groups":[{"key":"gemini","name":"Gemini Models","label":"Gemini 模型","buckets":[
           {"key":"gemini_weekly","group_key":"gemini","group_label":"Gemini 模型","short_group":"Gemini","window":"weekly","label":"每周额度","used":0,"remaining":100,"amount":100,"limited":false,"resets_at":9000,"reset_text":"6天23小时后重置"}]}],
         "missing_windows":["Gemini 5 小时","Claude/GPT 5 小时","Claude/GPT 每周"],"verification_required":true}
        """.utf8))
        assert(sample.antigravity?.missingWindows?.count == 3 && sample.antigravity?.verificationRequired == true)
        let verification = NSHostingView(rootView: AntigravityCard(store: sample).frame(width: 288).padding(16)
            .background(Color(nsColor: .windowBackgroundColor)))
        let verificationWindow = window(verification, size: verification.fittingSize)
        let popoverView = NSHostingView(rootView: PopoverView(store: store, openID: UUID(), animateBar: false))
        let popoverWindow = window(popoverView, size: NSSize(width: 320, height: 720))

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            popoverView.layoutSubtreeIfNeeded()
            let scrollers = scrollViews(in: popoverView)
            assert(scrollers.contains { ($0.documentView?.frame.height ?? 0) > $0.contentSize.height })
            assert(popoverView.fittingSize.height <= 740)
            assert(popoverView.fittingSize.height > 400)
            if let bitmap = popoverView.bitmapImageRepForCachingDisplay(in: popoverView.bounds) {
                popoverView.cacheDisplay(in: popoverView.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent(".build/popover-scroll.png"))
            }
            normal.layoutSubtreeIfNeeded()
            if let rep = normal.bitmapImageRepForCachingDisplay(in: normal.bounds) {
                normal.cacheDisplay(in: normal.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent(".build/popover-normal.png"))
            }
            normalWindow.orderOut(nil)
            verification.layoutSubtreeIfNeeded()
            assert(verification.fittingSize.width > 0 && verification.fittingSize.height > 0)
            if let rep = verification.bitmapImageRepForCachingDisplay(in: verification.bounds) {
                verification.cacheDisplay(in: verification.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent(".build/agy-verify.png"))
            }
            verificationWindow.orderOut(nil)
            row.layoutSubtreeIfNeeded()
            chart.layoutSubtreeIfNeeded()
            assert(chart.fittingSize.height <= UsageChartPanel.size.height)
            if let bitmap = chart.bitmapImageRepForCachingDisplay(in: chart.bounds) {
                chart.cacheDisplay(in: chart.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent(".build/chart-models.png"))
            }
            let rows = trackingViews(in: row).filter { $0.debugTag == "row" }
            let panels = trackingViews(in: chart).filter { $0.debugTag == "panel" }
            assert(rows.count == 1 && panels.count == 1)
            assert(!rowWindow.isKeyWindow && !chartWindow.isKeyWindow)
            let plot = panels[0]
            func pointer(_ x: CGFloat, _ y: CGFloat) {
                let screen = chartWindow.convertPoint(toScreen: plot.convert(NSPoint(x: x, y: y), to: nil))
                plot.updateHover(atScreenPoint: screen)
            }
            // Drive the production panel tracker across all seven dates without a mouse exit.
            let plotY = (0..<Int(plot.bounds.height)).first { y in
                pointer(30, CGFloat(y))
                return chartState.dayHover.index == 0
            }
            assert(plotY != nil, "Rendered chart did not expose its plot bounds")
            for column in [0, 1, 2, 3, 4, 5, 6, 0, 5, 1] {
                pointer(12 + (CGFloat(column) + 0.5) * (plot.bounds.width - 24) / 7, CGFloat(plotY!))
                assert(chartState.dayHover.index == column)
            }
            pointer(2, 2)
            assert(chartState.dayHover.index == nil)
            plot.updateHover(atScreenPoint: NSPoint(x: 10000, y: 10000))
            for view in rows + panels {
                assert(view.bounds.width > 0 && view.bounds.height > 0)
                view.updateTrackingAreas()
                view.updateTrackingAreas()
                assert(view.trackingAreas.count == 1)
                let options = view.trackingAreas[0].options
                assert(options.contains(.activeAlways) && options.contains(.mouseMoved))
                var events: [Bool] = []
                view.onHover = { inside, _ in events.append(inside) }
                let local = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
                let point = view.window!.convertPoint(toScreen: view.convert(local, to: nil))
                view.updateHover(atScreenPoint: point)
                view.updateHover(atScreenPoint: point)
                assert(events == [true])
                view.updateHover(atScreenPoint: point, repeatInside: true)
                assert(events == [true, true])
                view.updateHover(atScreenPoint: NSPoint(x: 10000, y: 10000))
                assert(events == [true, true, false])
            }
            let tracker = rows[0]
            var exits: [Bool] = []
            tracker.onHover = { inside, _ in exits.append(inside) }
            let point = rowWindow.convertPoint(toScreen: tracker.convert(NSPoint(x: 5, y: 5), to: nil))
            tracker.updateHover(atScreenPoint: point)
            // Leave the offscreen row without delivering mouseExited or any model refresh.
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
            assert(exits == [true, false] && !tracker.isInside)
            tracker.updateHover(atScreenPoint: point)
            rowWindow.contentView = NSView()
            assert(exits == [true, false, true, false])
            rowWindow.orderOut(nil)
            chartWindow.orderOut(nil)
            popoverWindow.orderOut(nil)
            print("Hover and scroll checks passed: long errors, bounded height, inactive row, panel, refresh and late exits.")
            app.terminate(nil)
        }
        app.run()
    }

    @MainActor static func scrollViews(in view: NSView) -> [NSScrollView] {
        let own = (view as? NSScrollView).map { [$0] } ?? []
        return own + view.subviews.flatMap { scrollViews(in: $0) }
    }

    @MainActor static func trackingViews(in view: NSView) -> [HoverTrackingView] {
        let own = (view as? HoverTrackingView).map { [$0] } ?? []
        return own + view.subviews.flatMap { trackingViews(in: $0) }
    }

    @MainActor static func window(_ content: NSView, size: NSSize) -> NSWindow {
        content.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: content.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = content
        window.setFrameOrigin(NSPoint(x: -2000, y: -2000))
        window.orderFront(nil)
        return window
    }
}
