import Combine
import Darwin
import Foundation
import Security
import SwiftUI

struct DeepSeekKeyFile {
    let url: URL
    static let local = Self(url: SettingsPayload.script.deletingLastPathComponent()
        .appendingPathComponent("deepseek.key"))

    func read() throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    func save(_ key: Data?, replacing: Bool = true) throws {
        guard let key else {
            guard unlink(url.path) == 0 || errno == ENOENT else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            return
        }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // mkstemp creates a 0600 file before any key bytes are written.
        var path = Array(folder.appendingPathComponent(".deepseek-XXXXXX").path.utf8CString)
        let fd = mkstemp(&path)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { unlink(path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: key)
        try handle.close()
        // Migration must not overwrite a key just saved by the other app.
        let status = replacing ? rename(path, url.path) : link(path, url.path)
        guard status == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}

// Only the explicit migration button accesses the item saved by previous versions.
private enum LegacyDeepSeekKey {
    static let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.codexusage.deepseek",
        kSecAttrAccount as String: "official-api"
    ]

    static func read() throws -> Data? {
        var query = item
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let key = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return key
    }
}

struct DeepSeekBalance: Decodable {
    struct Row: Decodable {
        let currency, totalBalance, grantedBalance, toppedUpBalance: String
    }
    static func amount(_ original: String, progress: Double) -> String {
        // The settled frame always uses the exact decimal string from the API.
        guard progress < 1, let value = Double(original), value.isFinite else { return original }
        let places = original.split(separator: ".").dropFirst().first?.count ?? 0
        guard places <= 15 else { return original }
        return String(format: "%.*f", places, value * progress)
    }

    let isAvailable: Bool?
    let balanceInfos: [Row]?
    let error: String?

    func menuMetric(_ definition: MenuBarMetric, updated: Date?) -> MenuBarMetric {
        var metric = definition
        // The API can return separate currencies; never add different currencies together.
        let row = balanceInfos?.first { $0.currency == "CNY" } ?? balanceInfos?.first
        metric.balanceAmount = error == nil ? row?.totalBalance : nil
        metric.balanceCurrency = row?.currency
        metric.updated = updated?.timeIntervalSince1970
        return metric
    }
}

@MainActor
final class DeepSeekStore: ObservableObject {
    @Published private(set) var balance: DeepSeekBalance?
    @Published private(set) var message: String?
    @Published private(set) var loading = false
    @Published private(set) var configured = false
    var onChange: (() -> Void)?
    private(set) var updatedAt: Date?
    private(set) var balanceRevision = 0
    private var generation = 0
    private var enabled = false
    private static let keyChanged = Notification.Name("local.codexusage.deepseekKeyChanged")
    private var keyObserver: AnyCancellable?

    init() {
        keyObserver = DistributedNotificationCenter.default().publisher(for: Self.keyChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self, self.enabled,
                      notification.object as? String != String(ProcessInfo.processInfo.processIdentifier) else { return }
                self.reset()
                self.refresh(enabled: true)
            }
    }

    private func notifyKeyChanged() {
        DistributedNotificationCenter.default().post(name: Self.keyChanged,
                                                    object: String(ProcessInfo.processInfo.processIdentifier))
    }

    func refresh(enabled: Bool) {
        self.enabled = enabled
        guard enabled else {
            reset()
            return
        }
        guard !loading else { return }
        loading = true
        let current = generation
        DispatchQueue.global(qos: .utility).async {
            var model: DeepSeekBalance?
            var errorMessage: String?
            var hasKey = false
            do {
                if let key = try DeepSeekKeyFile.local.read() {
                    hasKey = true
                    let script = SettingsPayload.script.deletingLastPathComponent()
                        .appendingPathComponent("deepseek_usage.py")
                    let data = try pythonOutput(script: script, arguments: [], input: key)
                    let decoder = JSONDecoder()
                    decoder.keyDecodingStrategy = .convertFromSnakeCase
                    model = try decoder.decode(DeepSeekBalance.self, from: data)
                    errorMessage = model?.error
                }
            } catch {
                errorMessage = hasKey ? "无法读取 DeepSeek 余额，请稍后刷新" : "无法读取 API Key，请检查本机文件权限"
            }
            DispatchQueue.main.async { [model, errorMessage, hasKey] in
                guard self.generation == current else { return }
                self.loading = false
                self.configured = hasKey
                if errorMessage == nil, model?.balanceInfos != nil {
                    self.balanceRevision += 1
                    self.updatedAt = Date()
                } else {
                    self.updatedAt = nil
                }
                self.balance = model
                self.message = errorMessage
                self.onChange?()
            }
        }
    }

    private func reset() {
        generation += 1
        loading = false
        balance = nil
        updatedAt = nil
        message = nil
        configured = false
        onChange?()
    }

    func migrateLegacyKey() -> Bool {
        do {
            let file = DeepSeekKeyFile.local
            guard try file.read() == nil else {
                message = "本机已有密钥，请使用“移除”或直接更换。"
                return false
            }
            guard let old = try LegacyDeepSeekKey.read() else {
                message = "未找到旧密钥，可直接输入 API Key。"
                return false
            }
            try file.save(old, replacing: false)
            guard try file.read() == old else { throw CocoaError(.fileWriteUnknown) }
            notifyKeyChanged()
            let status = SecItemDelete(LegacyDeepSeekKey.item as CFDictionary)
            reset()
            if status != errSecSuccess && status != errSecItemNotFound {
                configured = true
                message = "本机密钥已保存，旧条目仍在钥匙串中。"
                return false
            }
            refresh(enabled: true)
            return true
        } catch {
            message = "迁移失败，旧密钥已保留。可重新输入 API Key。"
            return false
        }
    }

    func save(_ key: String?) -> Bool {
        let value = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value, (value.isEmpty || value.utf8.count > 4096 ||
                       !value.utf8.allSatisfy({ (33...126).contains($0) })) {
            message = "请输入有效的 DeepSeek API Key"
            return false
        }
        do {
            try DeepSeekKeyFile.local.save(value.map { Data($0.utf8) })
        } catch {
            message = "无法更新 API Key，请检查本机文件权限"
            return false
        }
        notifyKeyChanged()
        reset()
        if value != nil { refresh(enabled: true) }
        return true
    }
}

final class DeepSeekKeyEditor: ObservableObject {
    @Published var editing = false
    @Published var key = ""

    func close() {
        key = ""
        editing = false
    }
}

struct DeepSeekCard<Title: View>: View {
    @ObservedObject var store: DeepSeekStore
    var animate = true
    var showBreakdown = true
    @ViewBuilder let title: (String) -> Title
    @StateObject private var editor = DeepSeekKeyEditor()

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 6) {
                title(editor.editing ? "DeepSeek API 密钥" : "DeepSeek 官方余额")
                Spacer()
                if store.loading { ProgressView().controlSize(.small) }
                Button {
                    editor.key = ""
                    editor.editing.toggle()
                } label: {
                    if editor.editing || store.configured {
                        Image(systemName: editor.editing ? "xmark" : "key")
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    } else {
                        Text("配置密钥").font(.system(size: 11))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(editor.editing ? "取消" : (store.configured ? "管理密钥" : "配置密钥"))
                .help(editor.editing ? "取消" : (store.configured ? "管理密钥" : "配置密钥"))
            }
            if editor.editing {
                DeepSeekKeyForm(store: store, editor: editor)
            }
            if let message = store.message {
                Text(message).foregroundStyle(.orange)
            } else if !editor.editing, let balance = store.balance, let rows = balance.balanceInfos {
                UsageCountUp(animate: animate) { progress in
                    VStack(alignment: .leading, spacing: 11) {
                        ForEach(rows.indices, id: \.self) { index in
                            let row = rows[index]
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text("总余额").font(.system(size: 12)).foregroundStyle(.secondary)
                                Spacer()
                                Text(row.currency).font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                Text(DeepSeekBalance.amount(row.totalBalance, progress: progress))
                                    .accessibilityLabel(row.totalBalance)
                                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                            }
                            if showBreakdown {
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 20) { balanceParts(row, progress: progress) }.fixedSize()
                                    VStack(alignment: .leading, spacing: 6) { balanceParts(row, progress: progress) }
                                }
                                .font(.system(size: 11.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .opacity(0.6 + 0.4 * progress)
                }
                .id(store.balanceRevision)
                if rows.isEmpty { Text("接口未返回余额明细").foregroundStyle(.secondary) }
                if balance.isAvailable == false { Text("余额不足，API 调用不可用").foregroundStyle(.orange) }
            } else if !store.loading && !editor.editing {
                Text("配置官方 API Key 后可查看账户余额。").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11.5))
    }

    @ViewBuilder private func balanceParts(_ row: DeepSeekBalance.Row, progress: Double) -> some View {
        Text("充值 \(DeepSeekBalance.amount(row.toppedUpBalance, progress: progress))")
            .accessibilityLabel("充值 \(row.toppedUpBalance)")
        Text("赠送 \(DeepSeekBalance.amount(row.grantedBalance, progress: progress))")
            .accessibilityLabel("赠送 \(row.grantedBalance)")
    }

}

struct DeepSeekKeyForm: View {
    @ObservedObject var store: DeepSeekStore
    @ObservedObject var editor: DeepSeekKeyEditor
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: "key")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                SecureField(store.configured ? "输入新密钥" : "输入 API Key", text: $editor.key)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .onSubmit { saveKey() }
                Button(action: saveKey) {
                    Text("保存")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(Capsule().fill(Color.primary.opacity(0.09)))
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .help("保存到本机")
            }
            .padding(.leading, 9)
            .padding(.trailing, 4)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))

            HStack {
                Link(destination: URL(string: "https://platform.deepseek.com/api_keys")!) {
                    HStack(spacing: 3) {
                        Text("获取 API Key")
                        Image(systemName: "arrow.up.right").font(.system(size: 8, weight: .medium))
                    }
                }
                Spacer()
                if store.configured {
                    Button("移除密钥") {
                        if store.save(nil) { editor.close() }
                    }
                } else {
                    Button("迁移旧密钥") {
                        if store.migrateLegacyKey() { editor.close() }
                    }
                    .help("从旧版钥匙串迁移到本机文件，保存成功后移除旧条目")
                }
            }
            .font(.system(size: 10.5))
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .frame(minHeight: 20)
        }
        .onAppear { fieldFocused = true }
        .onExitCommand { editor.close() }
    }

    private var canSave: Bool {
        !editor.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func saveKey() {
        if canSave && store.save(editor.key) { editor.close() }
    }
}
