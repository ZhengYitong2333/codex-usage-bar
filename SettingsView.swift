import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    @StateObject private var deepSeek = DeepSeekStore()
    @State private var appearanceExpanded = false
    @State private var restoreAppearance: Bool?
    @State private var metricFrames: [MetricID: CGRect] = [:]
    @State private var dragFrames: [MetricID: CGRect] = [:]
    @State private var draggedMetric: MetricID?
    var preview = false
    private var source: SettingsSource? { SettingsSource(rawValue: store.selectedTab) }
    private var title: String {
        store.selectedTab == "general" ? "通用" : store.selectedTab == "appearance" ? "菜单栏" : source?.rawValue ?? "设置"
    }

    var body: some View {
        let restoringAppearance = restoreAppearance == true
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: Binding<String?>(get: { store.selectedTab }, set: { if let page = $0 { store.selectedTab = page } })) {
                    sidebarLabel("通用", icon: "gearshape").tag("general")
                    sidebarLabel("菜单栏", icon: "menubar.rectangle").tag("appearance")
                    Section("数据源") {
                        ForEach(store.sources, id: \.self) { item in
                            sidebarLabel(item.rawValue, icon: item.icon).tag(item.rawValue)
                        }
                    }
                }
                .listStyle(.sidebar)
                .safeAreaInset(edge: .bottom) {
                    Menu {
                        ForEach(SettingsSource.allCases, id: \.self) { item in
                            Button { store.addSource(item) } label: {
                                Label(item.rawValue + (store.sources.contains(item) ? "（已添加）" : ""),
                                      systemImage: store.sources.contains(item) ? "checkmark" : item.icon)
                            }.disabled(store.sources.contains(item))
                        }
                    } label: { Label("添加数据源", systemImage: "plus") }
                    .menuStyle(.borderlessButton).fixedSize().font(.system(size: 12))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                }
            }.frame(width: 190)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                if store.failed || !store.message.isEmpty {
                    HStack {
                        Text(store.message).font(.system(size: 12)).foregroundStyle(store.failed ? Color.red : Color.secondary)
                        Spacer(minLength: 8)
                        if store.failed && store.hasEdits {
                            Button("重试") { store.save() }
                            Button("放弃更改") { store.discardPending() }
                        }
                    }.padding(.horizontal, 24).padding(.vertical, 8)
                }
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(store.selectedTab)
                    .disabled(!store.settingsLoaded)
            }
            .background(Color.primary.opacity(0.035))
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .font(.system(size: 14))
        .frame(minWidth: 650, idealWidth: 780, maxWidth: 920, minHeight: 500, idealHeight: 720, maxHeight: 900)
        .background(SettingsWindowLifecycle(store: store, title: title))
        .task(id: store.selectedTab) {
            if source == .codex && !preview { await store.refreshAvailability() }
        }
        .alert(restoringAppearance ? "恢复外观默认值？" : "恢复通用默认设置？",
               isPresented: Binding(get: { restoreAppearance != nil }, set: { if !$0 { restoreAppearance = nil } })) {
            Button("取消", role: .cancel) { restoreAppearance = nil }
            Button("恢复默认值") {
                store.restoreDefaults(appearance: restoringAppearance)
                restoreAppearance = nil
            }
        } message: {
            Text(restoringAppearance ? "仅重置字号、字重、宽度和偏移，保留显示项目及顺序。" : "仅重置本页偏好，保留数据源、账户和菜单栏项目。")
        }
    }

    private var pageIcon: String {
        source?.icon ?? (store.selectedTab == "appearance" ? "menubar.rectangle" : "gearshape")
    }
    private var pageSubtitle: String {
        switch source {
        case .codex: return "管理 Codex 账户额度和弹窗显示。"
        case .openCode: return "管理 Go 额度、本地用量和弹窗显示。"
        case .deepSeek: return "查看账户余额，管理余额和明细的显示方式。"
        case .claude: return "连接 Claude Code，管理订阅额度的显示。"
        case nil: return store.selectedTab == "appearance" ? "选择菜单栏显示的项目，调整顺序和外观。" : "设置刷新频率、额度显示和提醒。"
        }
    }

    @ViewBuilder private var detail: some View {
        if let source { sourceSettings(source) }
        else if store.selectedTab == "appearance" { menuSettings }
        else { generalSettings }
    }

    private var pageColor: Color { SettingsPageColor.color(for: title) }

    private func sidebarLabel(_ title: String, icon: String) -> some View {
        Label { Text(title) } icon: {
            if let source = SettingsSource(rawValue: title) {
                SourceBrandIcon(source: source, size: 23)
            } else {
                Image(systemName: icon).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white).frame(width: 21, height: 21)
                    .background(SettingsPageColor.color(for: title).gradient, in: RoundedRectangle(cornerRadius: 5))
            }
        }.font(.system(size: 14)).padding(.vertical, 3)
    }

    private var generalSettings: some View {
        SettingsPage(title: title, icon: pageIcon, subtitle: pageSubtitle, color: pageColor) {
            SettingsGroup("更新") {
                settingsRow("刷新间隔") {
                    Picker("刷新间隔", selection: $store.draft.refresh_minutes) {
                        ForEach([1, 2, 5, 10, 15, 30], id: \.self) { Text("每 \($0) 分钟").tag($0) }
                    }.labelsHidden().fixedSize()
                    Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .help("立即刷新所有数据源").accessibilityLabel("立即刷新")
                }
            }
            SettingsGroup("显示", footer: "用量与趋势适用于 Codex 和 OpenCode。") {
                settingsRow("额度显示") {
                    Picker("额度显示", selection: $store.draft.display) {
                        Text("剩余百分比").tag("remaining")
                        Text("已用百分比").tag("used")
                    }.labelsHidden().fixedSize()
                }
                Divider()
                Toggle("每日用量与趋势", isOn: $store.draft.show_tokens)
                Divider()
                settingsRow("重置时间") {
                    Picker("重置时间", selection: $store.draft.show_countdown) {
                        Text("倒计时").tag(true)
                        Text("日期与时间").tag(false)
                    }.labelsHidden().fixedSize()
                }
            }
            SettingsGroup("提醒") {
                settingsRow("数据过时") {
                    Picker("数据过时", selection: $store.draft.stale_minutes) {
                        ForEach([15, 30, 60, 120], id: \.self) { Text("超过 \($0) 分钟").tag($0) }
                    }.labelsHidden().fixedSize()
                }
                Divider()
                Toggle("低额度提示", isOn: $store.draft.low_quota_warning)
                if store.draft.low_quota_warning {
                    Divider()
                    settingsRow("剩余额度不超过") {
                        Picker("剩余额度不超过", selection: $store.draft.low_quota_threshold) {
                            ForEach([10, 20, 30], id: \.self) { Text("\($0)%").tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                }
            }
            HStack {
                Text("更改自动保存").font(.system(size: 12)).foregroundStyle(.tertiary)
                Spacer()
                Button("恢复默认设置…") { restoreAppearance = false }.controlSize(.small)
            }
        }
    }

    private func settingsRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title)
            Spacer(minLength: 12)
            content()
        }.frame(minHeight: 28)
    }

    private var menuPreview: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("菜单栏预览").font(.subheadline.weight(.medium))
                Spacer()
                Text("示例数据 · 实际比例").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ScrollView(.horizontal) {
                let values = store.draft.menu_bar_items.map { id in
                    guard var metric = store.catalog.first(where: { $0.id == id }) else {
                        return MenuBarValue(label: id.provider, value: "—", tooltip: "暂不可用")
                    }
                    if metric.isBalance { metric.balanceAmount = "128.50"; metric.balanceCurrency = "CNY" }
                    return metric.reading(used: 18, display: store.draft.display)
                }
                Image(nsImage: MenuBarRenderer.make(values: values, icon: store.draft.menuBarStyle))
                    .renderingMode(.template).foregroundStyle(.primary)
                    .frame(height: 22).padding(.vertical, 12).padding(.horizontal, 14)
            }
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var menuSettings: some View {
        SettingsPage(title: title, icon: pageIcon, subtitle: pageSubtitle, color: pageColor) {
            menuPreview
            SettingsGroup("显示项目", footer: "拖动手柄调整顺序。至少保留一项。") {
                ForEach(store.draft.menu_bar_items) { id in
                    metricRow(id)
                    Divider()
                }
                Menu {
                    ForEach(store.sources, id: \.self) { source in
                        let metrics = store.catalog.filter { $0.provider == source.id }
                        if !metrics.isEmpty {
                            Section(source.rawValue) {
                                ForEach(metrics) { metric in
                                    Button { store.selectMetric(metric, enabled: true) } label: {
                                        Label(metric.automatic ? "主额度（自动）" : metric.quotaLabel ?? metric.label,
                                              systemImage: store.draft.menu_bar_items.contains(metric.id) ? "checkmark" : "plus")
                                    }.disabled(store.draft.menu_bar_items.contains(metric.id))
                                }
                            }
                        }
                    }
                } label: { Label("添加项目…", systemImage: "plus") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            SettingsGroup {
                DisclosureGroup("外观微调", isExpanded: $appearanceExpanded) {
                    Divider().padding(.vertical, 4)
                    stepper("标签字号", value: $store.draft.label_size, range: 6...10)
                    stepper("数字字号", value: $store.draft.value_size, range: 10...15)
                    settingsRow("数字字重") {
                        Picker("数字字重", selection: $store.draft.weight) {
                            Text("常规").tag("regular")
                            Text("中等").tag("medium")
                            Text("半粗").tag("semibold")
                        }.labelsHidden().fixedSize()
                    }
                    stepper("组件宽度", value: $store.draft.width, range: 30...44)
                    stepper("数字向上偏移", value: $store.draft.value_offset, range: -2...2)
                    Button("恢复外观默认值…") { restoreAppearance = true }.padding(.top, 6)
                }
            }
        }
        .coordinateSpace(name: "menuItems")
        .onPreferenceChange(MetricRowFrames.self) { metricFrames = $0 }
    }

    private func stepper(_ label: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text("\(value.wrappedValue) pt").monospacedDigit().foregroundStyle(.secondary)
            Stepper(label, value: value, in: range).labelsHidden().fixedSize()
        }
    }

    private func metricRow(_ id: MetricID) -> some View {
        let metric = store.catalog.first { $0.id == id }
        let source = SettingsSource.allCases.first { $0.id == id.provider }
        let index = store.draft.menu_bar_items.firstIndex(of: id) ?? 0
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                .frame(width: 16, height: 28).contentShape(Rectangle())
                .help("拖动调整顺序")
                .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("menuItems"))
                    .onChanged { _ in
                        if draggedMetric == nil { dragFrames = metricFrames; draggedMetric = id }
                    }
                    .onEnded { value in
                        if let target = dragFrames.first(where: { $0.value.contains(value.location) })?.key {
                            store.moveMetric(id, to: target)
                        }
                        draggedMetric = nil
                        dragFrames = [:]
                    })
            if let source { SourceBrandIcon(source: source, size: 24) }
            else { Image(systemName: "questionmark.square").frame(width: 24).foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: 3) {
                Text(source?.rawValue ?? id.provider)
                Text(metric.map { $0.automatic ? "主额度（自动）" : $0.quotaLabel ?? $0.label } ?? "此版本暂不支持")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("上移") { store.moveMetric(id, by: -1) }.disabled(index == 0)
                Button("下移") { store.moveMetric(id, by: 1) }.disabled(index == store.draft.menu_bar_items.count - 1)
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("调整顺序")
            Button {
                if let metric { store.selectMetric(metric, enabled: false) }
            } label: { Image(systemName: "minus.circle") }
            .buttonStyle(.borderless)
            .disabled(store.draft.menu_bar_items.count == 1 || metric == nil)
            .accessibilityLabel("移除 " + (metric?.label ?? id.provider))
            .help(store.draft.menu_bar_items.count == 1 ? "至少保留一个菜单栏项目" : "移除项目")
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .opacity(draggedMetric == id ? 0.55 : 1)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: MetricRowFrames.self, value: [id: geometry.frame(in: .named("menuItems"))])
        })

    }

    private func sourceSettings(_ source: SettingsSource) -> some View {
        SettingsPage(title: title, icon: pageIcon, subtitle: pageSubtitle, color: pageColor) {
            switch source {
            case .codex:
                SettingsGroup("账户") {
                    LabeledContent("可用额度窗口", value: availableQuotaText)
                    Link("打开 Codex 官方用量页面", destination: URL(string: "https://chatgpt.com/codex/settings/usage")!)
                }
            case .openCode:
                SettingsGroup("账户") {
                    Text("使用本机 OpenCode 的登录状态").foregroundStyle(.secondary)
                    Link("打开 OpenCode 控制台", destination: URL(string: "https://opencode.ai/console")!)
                }
            case .claude:
                if preview { SettingsGroup("Claude Code") { LabeledContent("状态栏同步", value: "未连接") } }
                else { ClaudeAccountSettings(display: store.draft.display) }
            case .deepSeek:
                if preview { SettingsGroup("账户") { LabeledContent("API 密钥", value: "未配置") } }
                else {
                    DeepSeekAccountSettings(store: deepSeek)
                        .onAppear { deepSeek.refresh(enabled: true) }
                        .onDisappear { deepSeek.refresh(enabled: false) }
                }
            }
            SettingsGroup("弹窗卡片") {
                Toggle("显示弹窗卡片", isOn: Binding(get: { store.draft[keyPath: source.visibility] }, set: {
                    if $0 || store.visibleCardCount > 1 { store.draft[keyPath: source.visibility] = $0 }
                }))
                .disabled(store.draft[keyPath: source.visibility] && store.visibleCardCount == 1)
                .help("至少保留一张弹窗卡片")
                Divider()
                Button("通用显示设置…") { store.selectedTab = "general" }
                    .buttonStyle(.link)
            }
            switch source {
            case .codex:
                SettingsGroup("额度", footer: "菜单栏显示的额度可在“菜单栏”中单独选择。") {
                    Toggle("显示 Codex 额度", isOn: $store.draft.codex_show_quota)
                    Divider()
                    HStack(spacing: 28) {
                        Toggle("5 小时", isOn: $store.draft.codex_show_primary)
                        Toggle("每周", isOn: $store.draft.codex_show_secondary)
                    }.toggleStyle(.checkbox).padding(.vertical, 6).disabled(!store.draft.codex_show_quota)
                }
            case .openCode: openCodeOptions
            case .deepSeek:
                SettingsGroup("余额明细", footer: "可在“菜单栏”中添加账户余额。") {
                    Toggle("显示充值与赠送明细", isOn: $store.draft.deepseek_show_breakdown)
                }
            case .claude: EmptyView()
            }
            VStack(alignment: .leading, spacing: 8) {
                Button("移除 \(source.rawValue)", role: .destructive) { store.removeSource(source) }
                    .disabled(store.removalReason(source) != nil)
                Text(store.removalReason(source) ?? "同时移除菜单栏项目和弹窗卡片，保留账户与专属配置。")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var openCodeOptions: some View {
        SettingsGroup("Go 额度", footer: "菜单栏显示的额度可在“菜单栏”中单独选择。") {
            Toggle("显示 Go 额度", isOn: $store.draft.opencode_show_go)
            Divider()
            HStack(spacing: 28) {
                Toggle("5 小时", isOn: $store.draft.opencode_show_rolling)
                Toggle("每周", isOn: $store.draft.opencode_show_weekly)
                Toggle("每月", isOn: $store.draft.opencode_show_monthly)
            }.toggleStyle(.checkbox).padding(.vertical, 6).disabled(!store.draft.opencode_show_go)
        }
        SettingsGroup("本地统计", footer: store.draft.show_tokens ? nil : "用量与趋势已在通用设置中关闭。") {
            settingsRow("统计范围") {
                Picker("统计范围", selection: $store.draft.opencode_days) {
                Text("近 7 日").tag(7)
                Text("近 30 日").tag(30)
                }.labelsHidden().fixedSize()
            }
            Divider()
            Toggle("详情中显示费用", isOn: $store.draft.opencode_show_cost)
        }
        SettingsGroup("OpenCode CLI", footer: "留空时自动查找已安装的 OpenCode。") {
            CommittedPathField(value: $store.draft.opencode_cli)
        }
    }

    private var availableQuotaText: String {
        guard store.availabilityKnown else { return store.probingAvailability ? "正在读取…" : "暂未获取" }
        let labels = ["primary", "secondary"].filter(store.canSelect).map(store.quotaLabel)
        return labels.isEmpty ? "暂无可用窗口" : labels.joined(separator: "、")
    }
}

private struct CommittedPathField: View {
    @Binding var value: String
    @State private var text: String
    init(value: Binding<String>) { _value = value; _text = State(initialValue: value.wrappedValue) }
    var body: some View {
        TextField("路径", text: $text, onEditingChanged: { if !$0 { commit() } }, onCommit: commit)
            .onDisappear(perform: commit)
    }
    private func commit() { if value != text { value = text } }
}

private struct MetricRowFrames: PreferenceKey {
    static let defaultValue: [MetricID: CGRect] = [:]
    static func reduce(value: inout [MetricID: CGRect], nextValue: () -> [MetricID: CGRect]) {
        value.merge(nextValue()) { _, next in next }
    }
}

/// Compact desktop groups keep the same spacing across every settings page.
struct SettingsPage<Content: View>: View {
    let title: String
    let icon: String
    let subtitle: String
    let color: Color
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center, spacing: 14) {
                    if let source = SettingsSource(rawValue: title) {
                        SourceBrandIcon(source: source, size: 48)
                    } else {
                        Image(systemName: icon).font(.system(size: 25, weight: .regular))
                            .foregroundStyle(.white).frame(width: 48, height: 48)
                            .background(color.gradient, in: RoundedRectangle(cornerRadius: 11))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).font(.system(size: 23, weight: .semibold))
                        Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8).padding(.bottom, 4)
                content
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28).padding(.bottom, 24).padding(.top, 12)
        }
        .font(.system(size: 14)).toggleStyle(SettingsSwitchStyle()).controlSize(.regular)
    }
}

struct SettingsGroup<Content: View>: View {
    private let title: String?
    private let footer: String?
    private let content: Content
    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.footer = footer; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 2) }
            VStack(alignment: .leading, spacing: 10) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
            if let footer { Text(footer).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 2) }
        }
    }
}

private struct SettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 12)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden().toggleStyle(.switch)
        }.frame(minHeight: 28)
    }
}

private enum SettingsPageColor {
    static func color(for title: String) -> Color {
        switch title {
        case "菜单栏": return .indigo
        case "Codex": return Color(red: 88 / 255, green: 86 / 255, blue: 1)
        case "OpenCode": return .primary
        case "DeepSeek": return Color(red: 77 / 255, green: 107 / 255, blue: 254 / 255)
        case "Claude": return Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255)
        default: return .gray
        }
    }
}

/// Original platform artwork is bundled locally; never tint a brand mark with selection color.
private struct SourceBrandIcon: View {
    let source: SettingsSource
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme
    private var filename: String {
        switch source {
        case .codex: return scheme == .dark ? "codex-dark.png" : "codex-light.png"
        case .openCode: return scheme == .dark ? "opencode-dark.png" : "opencode-light.png"
        case .deepSeek: return "deepseek.ico"
        case .claude: return "claude.ico"
        }
    }
    var body: some View {
        Group {
            if let image = SourceBrandAssets.images[filename] {
                Image(nsImage: image).resizable().renderingMode(.original).interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: source.icon).resizable().scaledToFit()
                    .foregroundStyle(SettingsPageColor.color(for: source.rawValue))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.2))
        .accessibilityHidden(true)
    }
}

private enum SourceBrandAssets {
    static let images: [String: NSImage] = {
        let files = ["codex-light.png", "codex-dark.png", "opencode-light.png", "opencode-dark.png", "deepseek.ico", "claude.ico"]
        return Dictionary(uniqueKeysWithValues: files.compactMap { name in
            guard let folder = Bundle.main.resourceURL,
                  let image = NSImage(contentsOf: folder.appendingPathComponent("Brands/" + name)) else { return nil }
            image.isTemplate = false
            return (name, image)
        })
    }()
}
