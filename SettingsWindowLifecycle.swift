import SwiftUI
import AppKit

/// Keeps native window chrome and flushes pending edits before the window closes.
struct SettingsWindowLifecycle: NSViewRepresentable {
    let store: SettingsStore
    let title: String
    func makeCoordinator() -> Coordinator { Coordinator(store: store) }
    func makeNSView(context: Context) -> WindowObserver { WindowObserver() }
    func updateNSView(_ view: WindowObserver, context: Context) {
        let coordinator = context.coordinator
        view.attach = { [weak coordinator] window in
            guard let coordinator else { return }
            if window.delegate !== coordinator {
                coordinator.original = window.delegate
                window.delegate = coordinator
            }
            window.title = title + " — 用量设置"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
            window.standardWindowButton(.zoomButton)?.isEnabled = false
        }
        if let window = view.window { view.attach?(window) }
    }
    final class WindowObserver: NSView {
        var attach: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { attach?(window) }
        }
    }
    @MainActor final class Coordinator: NSObject, NSWindowDelegate {
        let store: SettingsStore
        weak var original: NSWindowDelegate?
        private var closing = false
        private var allowed = false
        init(store: SettingsStore) { self.store = store }
        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || original?.responds(to: selector) == true
        }
        override func forwardingTarget(for selector: Selector!) -> Any? {
            original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
        }
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            sender.makeFirstResponder(nil)
            if allowed || (!store.hasEdits && !store.busy) { return original?.windowShouldClose?(sender) ?? true }
            guard !closing else { return false }
            closing = true
            Task {
                let canClose = await finishSettingsEdits(store)
                closing = false
                if canClose { allowed = true; sender.performClose(nil); allowed = false }
            }
            return false
        }
    }
}

@MainActor func finishSettingsEdits(_ store: SettingsStore) async -> Bool {
    while !(await store.flush()) {
        let alert = NSAlert()
        alert.messageText = "更改尚未保存"
        alert.informativeText = "设置目录可能暂时不可写。可以重试，或放弃未保存的更改。"
        alert.addButton(withTitle: "重试")
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "放弃更改")
        switch alert.runModal() {
        case .alertFirstButtonReturn: continue
        case .alertThirdButtonReturn: store.discardPending(); return true
        default: return false
        }
    }
    return true
}

@MainActor final class SettingsAppDelegate: NSObject, NSApplicationDelegate {
    weak var store: SettingsStore?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        sender.keyWindow?.makeFirstResponder(nil)
        guard let store, store.hasEdits || store.busy else { return .terminateNow }
        Task { sender.reply(toApplicationShouldTerminate: await finishSettingsEdits(store)) }
        return .terminateLater
    }
}
