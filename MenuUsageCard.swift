import AppKit

final class MenuUsageCard: NSView {
    private let column = NSStackView()

    init() {
        super.init(frame: .zero)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4
        column.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        addSubview(column)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init()") }

    private func label(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = font
        field.textColor = color
        return field
    }

    func addText(_ text: String, prominent: Bool = false, subdued: Bool = false, tint: NSColor? = nil) {
        column.addArrangedSubview(label(text, font: .systemFont(ofSize: prominent ? 14 : 12, weight: prominent ? .semibold : .regular),
                                        color: tint ?? (subdued ? .secondaryLabelColor : .labelColor)))
    }

    func addWindow(_ title: String, percent: String, used: Double, pace: Pace) {
        let row = NSStackView(views: [
            label(title, font: .systemFont(ofSize: 13, weight: .medium), color: .labelColor),
            label(percent, font: .monospacedDigitSystemFont(ofSize: 18, weight: .bold), color: .labelColor),
        ])
        row.spacing = 12
        column.addArrangedSubview(row)
        let bar = UsageBar(used: used, pace: pace)
        bar.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(bar)
        NSLayoutConstraint.activate([
            bar.widthAnchor.constraint(equalToConstant: 248),
            bar.heightAnchor.constraint(equalToConstant: 5),
        ])
    }

    func sizedForMenu() -> Self {
        let size = column.fittingSize
        column.frame = NSRect(origin: .zero, size: size)
        // The menu has no trailing inset for an NSMenuItem with a custom view.
        frame = NSRect(x: 0, y: 0, width: size.width + column.edgeInsets.right, height: size.height)
        return self
    }
}

private final class UsageBar: NSView {
    private let fraction: Double
    private let pace: Pace

    init(used: Double, pace: Pace) {
        fraction = max(0, min(1, used / 100))
        self.pace = pace
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(used:pace:)") }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(roundedRect: bounds, xRadius: 2.5, yRadius: 2.5)
        NSColor.quaternaryLabelColor.setFill()
        track.fill()
        guard fraction > 0 else { return }
        track.addClip()
        let tint: NSColor
        switch pace {
        case .safe: tint = .systemGreen
        case .close: tint = .systemOrange
        case .risk: tint = .systemRed
        case .unknown: tint = .systemGray
        }
        tint.setFill()
        NSRect(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height).fill()
    }
}
