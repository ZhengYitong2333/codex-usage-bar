import SwiftUI
import AppKit

@main struct CodexUsageSettingsApp: App {
    @NSApplicationDelegateAdaptor(SettingsAppDelegate.self) private var delegate
    @StateObject private var store = SettingsStore()
    var body: some Scene {
        Window("用量设置", id: "settings") {
            SettingsView(store: store).onAppear {
                delegate.store = store
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        .defaultSize(width: 780, height: 720)
        .windowResizability(.contentSize)
    }
}
