import AppKit
import Combine
import Foundation
import SwiftUI

struct AppUpdateInfo: Codable, Equatable {
    let status: String
    let currentVersion: String
    let latestVersion: String?
    let skippedVersion: String?
    let releaseName: String?
    let releaseNotes: String?
    let releaseUrl: String
    let publishedAt: String?
    let assetName: String?
    let assetUrl: String?
    let assetSize: Int?
    let sha256Url: String?
    let canAutoInstall: Bool
    let error: String?

    var isUpdateAvailable: Bool { status == "update_available" && latestVersion != nil }
    var releasePageURL: URL {
        URL(string: releaseUrl) ?? URL(string: "https://github.com/ZhengYitong2333/codex-usage-bar/releases")!
    }
}

struct AppUpdateProgress: Codable, Equatable {
    let stage: String
    let message: String?
    let progress: Double?
    let downloaded: Int?
    let total: Int?
    let installedApp: String?
}

enum UpdatePhase: Equatable {
    case idle
    case checking
    case upToDate(version: String)
    case available(AppUpdateInfo)
    case downloading(version: String, progress: Double?, downloaded: Int?, total: Int?)
    case verifying(version: String)
    case installing(version: String, message: String)
    case restarting(version: String)
    case failed(message: String, releaseURL: URL?)

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing, .restarting: return true
        default: return false
        }
    }
}

@MainActor
final class UpdateManager: ObservableObject {
    @Published private(set) var phase: UpdatePhase = .idle
    @Published private(set) var availableUpdate: AppUpdateInfo?
    @Published private(set) var lastCheckedAt: Date?
    @Published var bannerDismissed = false

    private struct CheckRecord: Codable, Equatable {
        var version: String
        var attempted: Date
        var succeeded: Date?
        var result: AppUpdateInfo?
        var failure: String?
    }
    private static let checkKey = "updateCheckRecord"
    private static let checkChanged = Notification.Name("local.codexusage.updateCheckChanged")
    private var observer: AnyCancellable?
    private var record: CheckRecord?
    private var skippedVersion: String?
    @Published private(set) var lastCheckError: String?
    private let now: () -> Date
    private let history: UserDefaults
    private var manualResultRequested = false
    private var checkHUDRequested = false
    private let updaterScript: URL
    private let settingsScript: URL
    private var activeProcess: Process?
    private var autoDismissTask: Task<Void, Never>?
    private var hudController: UpdateHUDController?

    static var currentVersion: String {
        if let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !short.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return short.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let versionFile = SettingsPayload.script.deletingLastPathComponent().appendingPathComponent("VERSION")
        if let text = try? String(contentsOf: versionFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return text
        }
        return "2.1.0"
    }

    static var installDirectory: URL {
        let bundle = Bundle.main.bundleURL
        let parent = bundle.deletingLastPathComponent()
        let path = bundle.path
        if path.hasSuffix(".app"),
           !path.contains("/.build/"), !path.contains("/dist/"),
           FileManager.default.isWritableFile(atPath: parent.path) {
            return parent
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
    }

    init(updaterScript: URL? = nil, settingsScript: URL = SettingsPayload.script,
         history: UserDefaults = UserDefaults(suiteName: "local.codexusage.updates")!,
         now: @escaping () -> Date = Date.init) {
        self.history = history
        self.now = now
        self.settingsScript = settingsScript
        self.updaterScript = updaterScript ?? settingsScript.deletingLastPathComponent()
            .appendingPathComponent("app_updater.py")
        syncHistory()
        observer = DistributedNotificationCenter.default().publisher(for: Self.checkChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncHistory() }
    }

    func syncHistory() {
        guard !phase.isBusy, let data = history.data(forKey: Self.checkKey),
              let saved = try? JSONDecoder().decode(CheckRecord.self, from: data),
              saved.version == Self.currentVersion, saved != record else { return }
        applyRecord(saved, manual: false)
    }

    private func applyRecord(_ saved: CheckRecord, manual: Bool) {
        let newSuccess = saved.succeeded != record?.succeeded
        record = saved
        lastCheckedAt = saved.succeeded
        lastCheckError = saved.failure
        let info = saved.result
        let skipped = skippedVersion ?? info?.skippedVersion
        if let info, info.isUpdateAvailable, manual || info.latestVersion != skipped {
            if availableUpdate?.latestVersion != info.latestVersion || newSuccess || manual { bannerDismissed = false }
            availableUpdate = info
            phase = .available(info)
        } else {
            availableUpdate = nil
            phase = manual ? .upToDate(version: saved.version) : .idle
            if !manual { dismissHUD() }
        }
    }

    private func finishCheck(_ result: AppUpdateInfo?, version: String) {
        let manual = manualResultRequested
        let date = now()
        var saved = record ?? CheckRecord(version: version, attempted: date)
        saved.attempted = date
        if let result, result.isUpdateAvailable || result.status == "up_to_date" || result.status == "skipped" {
            saved.succeeded = date
            saved.result = result
            saved.failure = nil
            applyRecord(saved, manual: manual)
            if checkHUDRequested && availableUpdate == nil { scheduleHUDDismiss(after: 2.2) }
        } else {
            let error = result?.error ?? "无法检查更新，请稍后重试"
            saved.failure = error
            record = saved
            lastCheckError = error
            phase = manual ? .failed(message: error, releaseURL: result?.releasePageURL)
                           : availableUpdate.map(UpdatePhase.available) ?? .idle
        }
        if let data = try? JSONEncoder().encode(saved) {
            history.set(data, forKey: Self.checkKey)
            DistributedNotificationCenter.default().post(name: Self.checkChanged, object: nil)
        }
    }

    func checkForUpdates(manual: Bool, showHUD: Bool = false) {
        if case .checking = phase {
            manualResultRequested = manualResultRequested || manual
            checkHUDRequested = checkHUDRequested || showHUD
            if showHUD { presentHUD() }
            return
        }
        guard !phase.isBusy else {
            if showHUD { presentHUD() }
            return
        }
        syncHistory()
        if !manual, let record {
            let date = now()
            if let last = record.succeeded, Calendar.autoupdatingCurrent.isDate(last, inSameDayAs: date) { return }
            if record.failure != nil, (0..<300).contains(date.timeIntervalSince(record.attempted)) { return }
        }
        manualResultRequested = manual
        checkHUDRequested = showHUD
        autoDismissTask?.cancel()
        phase = .checking
        if showHUD { presentHUD() }
        let script = updaterScript
        let current = Self.currentVersion
        DispatchQueue.global(qos: .utility).async {
            let args = ["check", "--current", current, "--include-skipped"]
            let result: AppUpdateInfo?
            if let data = try? pythonOutput(script: script, arguments: args) {
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                result = try? decoder.decode(AppUpdateInfo.self, from: data)
            } else {
                result = nil
            }
            DispatchQueue.main.async { self.finishCheck(result, version: current) }
        }
    }

    func presentAvailableUpdate() {
        if case .checking = phase {
            checkForUpdates(manual: true, showHUD: true)
            return
        }
        if phase.isBusy { presentHUD(); return }
        guard let info = availableUpdate else {
            checkForUpdates(manual: true, showHUD: true)
            return
        }
        autoDismissTask?.cancel()
        phase = .available(info)
        presentHUD()
    }

    func startInstall(_ info: AppUpdateInfo, showHUD: Bool = true) {
        guard !phase.isBusy else { return }
        guard info.canAutoInstall, let sha = info.sha256Url, let assetUrl = info.assetUrl, let version = info.latestVersion else {
            NSWorkspace.shared.open(info.releasePageURL)
            dismissHUD()
            return
        }
        autoDismissTask?.cancel()
        phase = .downloading(version: version, progress: 0, downloaded: 0, total: info.assetSize)
        if showHUD { presentHUD() }

        let script = updaterScript
        let appDir = Self.installDirectory.path
        let supportDir = settingsScript.deletingLastPathComponent().path
        var args = ["install", "--url", assetUrl, "--version", version,
                    "--app-dir", appDir, "--support-dir", supportDir, "--relaunch"]
        args += ["--sha256-url", sha]
        if let size = info.assetSize { args += ["--size", String(size)] }

        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [script.path] + args
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            DispatchQueue.main.async { self.activeProcess = process }
            do {
                try process.run()
            } catch {
                DispatchQueue.main.async {
                    self.activeProcess = nil
                    self.phase = .failed(message: "无法启动更新安装程序", releaseURL: info.releasePageURL)
                }
                return
            }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            var buffer = Data()
            var lastEvent: AppUpdateProgress?
            while true {
                let chunk = pipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<newline])
                    buffer.removeSubrange(...newline)
                    if let event = try? decoder.decode(AppUpdateProgress.self, from: line) {
                        lastEvent = event
                        DispatchQueue.main.async { self.applyProgress(event, version: version, releaseURL: info.releasePageURL) }
                    }
                }
            }
            if !buffer.isEmpty, let event = try? decoder.decode(AppUpdateProgress.self, from: buffer) {
                lastEvent = event
                DispatchQueue.main.async { self.applyProgress(event, version: version, releaseURL: info.releasePageURL) }
            }
            process.waitUntilExit()
            let status = process.terminationStatus
            let reason = process.terminationReason
            DispatchQueue.main.async {
                let wasCancelled = self.activeProcess == nil
                self.activeProcess = nil
                if wasCancelled || reason == .uncaughtSignal {
                    self.phase = .available(info)
                    return
                }
                if status == 0 && lastEvent?.stage == "done" {
                    self.phase = .restarting(version: version)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                        NSApp.terminate(nil)
                    }
                } else if case .failed = self.phase {
                    return
                } else {
                    let message = lastEvent?.message ?? "安装更新失败，可前往 GitHub 手动下载"
                    self.phase = .failed(message: message, releaseURL: info.releasePageURL)
                }
            }
        }
    }

    func cancelInstall() {
        guard let process = activeProcess else { return }
        activeProcess = nil
        if process.isRunning { process.terminate() }
        if let info = availableUpdate {
            phase = .available(info)
        } else {
            phase = .idle
            dismissHUD()
        }
    }

    func skipVersion(_ version: String) {
        autoDismissTask?.cancel()
        let script = settingsScript
        Task {
            do {
                try await Task.detached {
                    let data = try JSONSerialization.data(withJSONObject: ["skipped_version": version])
                    _ = try pythonOutput(script: script, arguments: ["--save-settings"], input: data)
                }.value
                syncSkippedVersion(version)
                DistributedNotificationCenter.default().post(
                    name: Notification.Name("local.codexusage.settingsChanged"), object: nil,
                    userInfo: ["skipped_version": version])
            } catch {
                if !phase.isBusy { phase = .failed(message: "未能保存跳过记录，请重试", releaseURL: nil) }
            }
        }
    }

    func dismissBanner() {
        bannerDismissed = true
        dismissHUD()
    }

    func syncSkippedVersion(_ skipped: String) {
        let cleaned = skipped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard skippedVersion != cleaned || availableUpdate?.latestVersion == cleaned else { return }
        skippedVersion = cleaned
        guard !phase.isBusy, let record, record.result?.isUpdateAvailable == true else { return }
        applyRecord(record, manual: false)
    }

    func presentHUD() {
        if hudController == nil {
            hudController = UpdateHUDController(manager: self)
        }
        hudController?.show()
    }

    func dismissHUD() {
        autoDismissTask?.cancel()
        hudController?.close()
    }

    private func scheduleHUDDismiss(after seconds: Double) {
        autoDismissTask?.cancel()
        autoDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.dismissHUD()
        }
    }

    private func applyProgress(_ event: AppUpdateProgress, version: String, releaseURL: URL) {
        switch event.stage {
        case "downloading":
            phase = .downloading(version: version, progress: event.progress,
                                 downloaded: event.downloaded, total: event.total)
        case "verifying":
            phase = .verifying(version: version)
        case "extracting", "installing":
            phase = .installing(version: version, message: event.message ?? "正在安装更新…")
        case "done":
            phase = .restarting(version: version)
        case "error":
            phase = .failed(message: event.message ?? "安装更新失败", releaseURL: releaseURL)
        default:
            break
        }
    }
}

func formatByteCount(_ bytes: Int) -> String {
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useKB, .useMB, .useGB]
    formatter.countStyle = .file
    return formatter.string(fromByteCount: Int64(max(0, bytes)))
}

// MARK: - Floating Progress HUD (capcap-style)

@MainActor
private final class UpdateHUDController {
    private let manager: UpdateManager
    private var panel: NSPanel?
    private var phaseObserver: AnyCancellable?

    init(manager: UpdateManager) {
        self.manager = manager
        self.phaseObserver = manager.$phase
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, let panel = self.panel, panel.isVisible else { return }
                    panel.contentView?.layoutSubtreeIfNeeded()
                    self.position(panel)
                }
            }
    }

    func show() {
        if let existing = panel {
            position(existing)
            existing.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKey()
            return
        }
        let hosting = NSHostingView(rootView: UpdateHUDView(manager: manager, onClose: { [weak self] in
            self?.close()
        }))
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 140),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .transient]
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.contentView = hosting
        self.panel = panel
        position(panel)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKey()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func close() {
        guard let panel else { return }
        panel.orderOut(nil)
    }

    private func position(_ panel: NSPanel) {
        let fitting = panel.contentView?.fittingSize ?? NSSize(width: 340, height: 140)
        let size = NSSize(width: max(300, fitting.width), height: max(84, fitting.height))
        let display = panel.isVisible ? panel.screen : NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        let screen = (display ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }
}

private struct UpdateHUDGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct UpdateHUDView: View {
    @ObservedObject var manager: UpdateManager
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch manager.phase {
            case .idle, .checking:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在检查更新…")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Button("关闭", action: onClose).controlSize(.small)
                }
            case .upToDate(let version):
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已是最新版本")
                            .font(.system(size: 13, weight: .semibold))
                        Text("当前版本 v\(version)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            case .available(let info):
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("发现新版本 v\(info.latestVersion ?? "")")
                                .font(.system(size: 14, weight: .semibold))
                            Text("当前 v\(info.currentVersion) → v\(info.latestVersion ?? "")")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    if let notes = info.releaseNotes, !notes.isEmpty {
                        ScrollView {
                            Text(notes)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 130)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                    }
                    HStack(spacing: 8) {
                        if let version = info.latestVersion {
                            Button("跳过此版本") { manager.skipVersion(version) }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("稍后提醒") { manager.dismissBanner() }
                            .controlSize(.small)
                        Button(info.canAutoInstall ? "立即更新" : "前往下载") {
                            manager.startInstall(info, showHUD: true)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            case .downloading(let version, let progress, let downloaded, let total):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("正在下载 v\(version)…")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        if let progress {
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let progress {
                        ProgressView(value: progress, total: 1.0)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    HStack {
                        if let downloaded, let total, total > 0 {
                            Text("\(formatByteCount(downloaded)) / \(formatByteCount(total))")
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        } else if let downloaded, downloaded > 0 {
                            Text("已下载 \(formatByteCount(downloaded))")
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("取消") { manager.cancelInstall() }
                            .controlSize(.small)
                    }
                }
            case .verifying(let version):
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("正在校验 v\(version)…")
                            .font(.system(size: 13, weight: .semibold))
                        Text("正在验证 SHA-256 完整性")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            case .installing(let version, let message):
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("正在安装 v\(version)…")
                            .font(.system(size: 13, weight: .semibold))
                        Text(message)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            case .restarting(let version):
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("v\(version) 安装完成")
                            .font(.system(size: 13, weight: .semibold))
                        Text("正在重新启动应用…")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            case .failed(let message, let releaseURL):
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("更新失败")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                    }
                    Text(message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if let releaseURL {
                            Button("前往 GitHub 下载") {
                                NSWorkspace.shared.open(releaseURL)
                                onClose()
                            }
                            .controlSize(.small)
                        }
                        Spacer()
                        Button("重试") { manager.checkForUpdates(manual: true, showHUD: true) }
                            .controlSize(.small)
                        Button("关闭", action: onClose)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 340)
        .background(UpdateHUDGlass())
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
    }
}
