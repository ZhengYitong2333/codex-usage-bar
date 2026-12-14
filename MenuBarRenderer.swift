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
        // A shared baseline keeps columns aligned even when a value is a dash.
        func line(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        }
        let rows = values.map { item -> (CTLine, CTLine) in
            let color = NSColor.black.withAlphaComponent(item.stale ? 0.55 : 1)
            return (line(item.label, [.foregroundColor: color, .font: labelFont]),
                    line(item.value, [.foregroundColor: color, .font: valueFont]))
        }
        func bounds(_ line: CTLine) -> CGRect { CTLineGetBoundsWithOptions(line, .useGlyphPathBounds) }
        let labelsBox = rows.reduce(CGRect.zero) { $0.union(bounds($1.0)) }
        let valuesBox = rows.reduce(bounds(line("0%", valueAttributes))) { $0.union(bounds($1.1)) }
        let scale = min(1, 19.5 / max(1, labelsBox.height + valuesBox.height))
        let top = 21.5 - labelsBox.maxY * scale
        let limit = top + labelsBox.minY * scale - 1.5 - valuesBox.height * scale
        let bottom = max(0.5, min(limit, 2 + CGFloat(icon?.valueOffset ?? 0))) - valuesBox.minY * scale
        var x: CGFloat = 0
        if let context = NSGraphicsContext.current?.cgContext {
            for (index, row) in rows.enumerated() {
                for (line, baseline) in [(row.0, top), (row.1, bottom)] {
                    context.saveGState()
                    context.textMatrix = .identity
                    context.translateBy(x: x + widths[index] / 2, y: baseline)
                    context.scaleBy(x: scale, y: scale)
                    context.textPosition = CGPoint(x: -bounds(line).midX, y: 0)
                    CTLineDraw(line, context)
                    context.restoreGState()
                }
                x += widths[index] + gap
            }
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
