import AppKit

struct MenuBarStyle: Codable, Equatable {
    var labelSize: Double?
    var valueSize: Double?
    var weight: String?
    var width: Double?
    var valueOffset: Double?
}


@MainActor
enum MenuBarRenderer {
    static func make(values: [MenuBarValue], icon: MenuBarStyle?) -> NSImage {
        let labelFont = NSFont.systemFont(ofSize: CGFloat(icon?.labelSize ?? 7), weight: .light)
        let weight: NSFont.Weight = icon?.weight == "semibold" ? .semibold : icon?.weight == "medium" ? .medium : .regular
        let valueFont = NSFont.systemFont(ofSize: CGFloat(icon?.valueSize ?? 12), weight: weight)
        let labelAttributes: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.black, .font: labelFont]
        let valueAttributes: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.black, .font: valueFont]
        // Measure with the stale marker in place so the item does not resize.
        let labels = values.map(\.label)
        let widths = zip(labels, values).map { label, value in
            max(CGFloat(icon?.width ?? 30), ceil(max((label as NSString).size(withAttributes: labelAttributes).width,
                                                    ((value.value.hasSuffix("!") ? value.value : value.value + "!") as NSString).size(withAttributes: valueAttributes).width)) + 2)
        }
        let gap: CGFloat = 8
        let width = widths.reduce(0, +) + CGFloat(max(0, values.count - 1)) * gap
        let image = NSImage(size: NSSize(width: max(1, width), height: 22))
        image.lockFocus()
        var x: CGFloat = 0
        for index in values.indices {
            let label = values[index].label
            let color = NSColor.black.withAlphaComponent(values[index].stale ? 0.55 : 1)
            var labelStyle = labelAttributes, valueStyle = valueAttributes
            labelStyle[.foregroundColor] = color
            valueStyle[.foregroundColor] = color
            let value = values[index].value
            let textWidth = max((label as NSString).size(withAttributes: labelAttributes).width,
                                (value as NSString).size(withAttributes: valueAttributes).width)
            let left = x + max(0, (widths[index] - textWidth) / 2)
            (label as NSString).draw(at: NSPoint(x: left, y: 12), withAttributes: labelStyle)
            (value as NSString).draw(at: NSPoint(x: left, y: CGFloat(icon?.valueOffset ?? 0)), withAttributes: valueStyle)
            x += widths[index] + gap
        }
        image.unlockFocus()
        image.isTemplate = true
        return image
    }

}

extension Preferences {
    var menuBarStyle: MenuBarStyle {
        MenuBarStyle(labelSize: Double(label_size), valueSize: Double(value_size),
                     weight: weight, width: Double(width), valueOffset: Double(value_offset))
    }
}
