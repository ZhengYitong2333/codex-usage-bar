import Foundation

struct MetricID: Codable, Hashable, Identifiable {
    var provider: String
    var meter: String
    var id: Self { self }
}

struct MenuBarMetric: Codable, Equatable, Identifiable {
    var provider: String
    var meter: String
    var label: String
    var quotaLabel: String?
    var shortLabel: String
    var automatic: Bool
    var displayKey: String
    var display: String
    var used: Double?
    var updated: Double?
    var balanceAmount: String?
    var balanceCurrency: String?
    var isBalance: Bool { provider == "deepseek" && meter == "balance" }
    var id: MetricID { MetricID(provider: provider, meter: meter) }

    static func selection(_ selected: [MetricID], metric: Self, enabled: Bool, catalog: [Self]) -> [MetricID] {
        var items = selected
        if enabled {
            let automaticIDs = Set(catalog.filter { $0.automatic }.map(\.id))
            items.removeAll { $0.provider == metric.provider && (metric.automatic || automaticIDs.contains($0)) }
            if !items.contains(metric.id) { items.append(metric.id) }
        } else if items.count > 1 {
            items.removeAll { $0 == metric.id }
        }
        return items
    }

    func reading(used: Double?, display: String, stale: Bool = false) -> MenuBarValue {
        if isBalance { return balanceReading(stale: stale) }
        let mode = display == "used" ? "已用" : "剩余"
        let value = used.flatMap { used -> String? in
            guard used.isFinite else { return nil }
            let bounded = min(100, max(0, used))
            return "\(Int((display == "used" ? bounded : 100 - bounded).rounded()))%"
        }
        let missingText = provider == "antigravity" ? "未返回" : "—"
        let missingTooltip = provider == "antigravity" ? "：账户接口未返回该窗口" : "：暂无数据"
        return MenuBarValue(label: shortLabel, value: (value ?? missingText) + (stale ? "!" : ""), stale: stale,
                            tooltip: label + (value.map { "：\(mode) " + $0 } ?? missingTooltip)
                                + (stale ? "（记录已过时）" : ""))
    }

    private func balanceReading(stale: Bool) -> MenuBarValue {
        guard let amount = balanceAmount, let number = Double(amount), number.isFinite,
              let currency = balanceCurrency, !currency.isEmpty else {
            return MenuBarValue(label: shortLabel, value: "—", tooltip: label + "：暂无数据，请在 DeepSeek 设置中检查账户")
        }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        let text = formatter.string(from: NSDecimalNumber(string: amount)) ?? amount
        let symbol = currency == "CNY" ? "¥" : currency == "USD" ? "$" : currency + " "
        return MenuBarValue(label: shortLabel, value: symbol + text + (stale ? "!" : ""), stale: stale,
                            tooltip: label + "：" + amount + " " + currency + (stale ? "（记录已过时）" : ""))
    }

}

struct MenuBarValue: Equatable {
    let label: String
    let value: String
    var stale = false
    var tooltip: String
}
