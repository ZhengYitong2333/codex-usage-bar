import SwiftUI
import AppKit

struct ClaudeAccountSettings: View {
    let display: String
    @StateObject private var connection = Connection()

    @MainActor private final class Connection: ObservableObject {
        @Published var report: ClaudeReport?
        @Published var busy = false

        func update(_ action: String) async {
            guard !busy else { return }
            busy = true
            report = await ClaudeReport.load(action)
            busy = false
        }
    }

    var body: some View {
        SettingsGroup("Claude Code") {
            HStack {
                Text("状态栏同步")
                Spacer()
                if connection.busy {
                    ProgressView().controlSize(.small)
                } else if let report = connection.report {
                    if report.error == nil {
                        Text(report.connected ? "已连接" : "未连接").foregroundStyle(.secondary)
                    }
                    Button(report.error != nil ? "重试" : report.connected ? "断开" : "连接") {
                        Task { await connection.update(report.error != nil ? "read" : report.connected ? "disconnect" : "connect") }
                    }
                }
            }
            if let error = connection.report?.error {
                Text(error).foregroundStyle(.orange)
            } else if let report = connection.report, report.connected {
                if report.windows.isEmpty {
                    Text(report.statusText).font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    ForEach(report.windows) { window in
                        LabeledContent(window.label, value: (display == "used" ? "已用 " : "剩余 ")
                                       + "\(Int(window.amount(display: display).rounded()))%")
                    }
                }
            } else {
                Text("连接后，Claude Code 会在订阅会话中同步 5 小时和每周额度。已有状态栏会继续显示。")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Link("打开 Claude 官方用量页面", destination: URL(string: "https://claude.ai/settings/usage")!)
        }
        .task { await connection.update("read") }
    }
}

struct DeepSeekAccountSettings: View {
    @ObservedObject var store: DeepSeekStore
    @StateObject private var editor = DeepSeekKeyEditor()

    var body: some View {
        SettingsGroup("账户") {
            HStack {
                Text("API 密钥")
                Spacer()
                if !editor.editing && (!store.loading || store.configured) {
                    Text(store.configured ? "已配置" : "未配置").foregroundStyle(.secondary)
                }
                Button(editor.editing ? "取消" : store.configured ? "更换密钥" : "添加密钥") {
                    if editor.editing { editor.close() } else { editor.editing = true }
                }
                .disabled(store.loading && !store.configured && !editor.editing)
            }
            if editor.editing {
                DeepSeekKeyForm(store: store, editor: editor).padding(.vertical, 3)
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("账户余额").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    Spacer()
                    if let date = store.updatedAt {
                        Text(date, style: .time).font(.system(size: 12)).foregroundStyle(.tertiary)
                            .help("上次成功查询的时间")
                    }
                    if store.loading {
                        ProgressView().controlSize(.small).accessibilityLabel("正在查询余额")
                    } else if store.configured {
                        Button { store.refresh(enabled: true) } label: {
                            Label("刷新余额", systemImage: "arrow.clockwise")
                        }.buttonStyle(.borderless)
                    }
                }
                if let rows = store.balance?.balanceInfos, !rows.isEmpty {
                    UsageCountUp(animate: true) { progress in
                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(rows.indices, id: \.self) { index in
                                let row = rows[index]
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(DeepSeekBalance.amount(row.totalBalance, progress: progress))
                                        .font(.system(size: 29, weight: .semibold, design: .rounded))
                                        .monospacedDigit().accessibilityLabel(row.totalBalance)
                                    Text(row.currency).foregroundStyle(.secondary)
                                }
                                Text("充值 \(row.toppedUpBalance)　·　赠送 \(row.grantedBalance)")
                                    .font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }.id(store.balanceRevision)
                } else if !store.loading && store.message == nil {
                    Text(store.configured ? "接口未返回余额明细" : "添加 API 密钥后可查询余额")
                        .foregroundStyle(.secondary)
                }
                if store.balance?.isAvailable == false {
                    Text("余额不足，API 调用不可用").foregroundStyle(.orange)
                }
                if let message = store.message { Text(message).foregroundStyle(.orange) }
            }
            .padding(.vertical, 4)
            Link("打开 DeepSeek 管理页面", destination: URL(string: "https://platform.deepseek.com/usage")!)
        }
    }
}
