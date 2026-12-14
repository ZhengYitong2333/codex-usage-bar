import AppKit
import SwiftUI

@main enum SettingsUITests {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let inspect = CommandLine.arguments[0].hasSuffix("SettingsPreview")
        let root = inspect ? Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            : URL(fileURLWithPath: CommandLine.arguments[1])
        var payload = try SettingsPayload.load(script: root.appendingPathComponent("codex_usage.py"), defaults: true)
        payload.settings.enabled_sources = ["codex", "opencode", "deepseek", "claude", "antigravity"]
        payload.settings.show_opencode = true
        payload.settings.show_deepseek = true
        payload.settings.show_claude = true
        payload.settings.show_antigravity = true
        payload.settings.menu_bar_items = [.init(provider: "codex", meter: "auto"), .init(provider: "opencode", meter: "weekly")]
        if inspect {
            app.setActivationPolicy(.regular)
            let store = SettingsStore(payload: payload, rememberSelection: false, persist: { _ in }, notify: {})
            store.selectedTab = "appearance"
            let view = NSHostingView(rootView: SettingsView(store: store, preview: true).environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.contentView = view
            window.appearance = NSAppearance(named: .darkAqua)
            window.center()
            window.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
            app.run()
            return
        }
        let scenarios: [(String, String, NSSize, ColorScheme)] = [
            ("general", "general", NSSize(width: 720, height: 600), .light),
            ("menu", "appearance", NSSize(width: 720, height: 600), .light),
            ("about", "about", NSSize(width: 720, height: 600), .light),
            ("codex", "Codex", NSSize(width: 720, height: 600), .light),
            ("opencode", "OpenCode", NSSize(width: 720, height: 600), .light),
            ("antigravity", "Antigravity", NSSize(width: 720, height: 600), .light),
            ("general-dark", "general", NSSize(width: 720, height: 600), .dark),
            ("menu-dark", "appearance", NSSize(width: 720, height: 600), .dark),
            ("opencode-dark", "OpenCode", NSSize(width: 720, height: 600), .dark),
            ("menu-small", "appearance", NSSize(width: 650, height: 500), .light),
            ("opencode-small", "OpenCode", NSSize(width: 650, height: 500), .light),
        ]
        var index = 0
        func captureNext() {
            guard index < scenarios.count else {
                print("Settings UI checks passed: three pages, light/dark, compact windows, close flush.")
                app.terminate(nil)
                return
            }
            let (name, page, size, scheme) = scenarios[index]
            let store = SettingsStore(payload: payload, rememberSelection: false, persist: { _ in
                try await Task.sleep(nanoseconds: 40_000_000)
            }, notify: {})
            store.selectedTab = page
            if name == "menu-small" || name == "menu-dark" {
                store.draft.label_size = 10
                store.draft.value_size = 15
                store.draft.value_offset = 2
            }
            let view = NSHostingView(rootView: SettingsView(store: store, preview: true).environment(\.colorScheme, scheme))
            view.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.setFrameOrigin(NSPoint(x: -2200, y: -2200))
            window.orderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                view.layoutSubtreeIfNeeded()
                assert(view.bounds.width == size.width && view.bounds.height == size.height)
                assert(window.title.contains(page == "appearance" ? "菜单栏" : page == "general" ? "通用" : page == "about" ? "关于" : page), name)
                if name.hasPrefix("menu"), let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(
                        to: root.appendingPathComponent(".build/\(name).png"))
                }
                // Closing must flush the debounce before the window disappears.
                store.draft.label_size = 9
                window.performClose(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    assert(!store.hasEdits && !store.busy && !window.isVisible,
                           "close: dirty=\(store.hasEdits) busy=\(store.busy) visible=\(window.isVisible) delegate=\(String(describing: window.delegate))")
                    index += 1
                    captureNext()
                }
            }
        }
        captureNext()
        app.run()
    }
}
