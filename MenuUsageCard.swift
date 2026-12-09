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

    func addChart(plan: [QuotaPoint], usage: WeeklyUsage, language: InterfaceLanguage) {
        let chart = WeeklyUsageChart(plan: plan, usage: usage, language: language)
        chart.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(chart)
        NSLayoutConstraint.activate([
            chart.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
            chart.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -28),
            chart.heightAnchor.constraint(equalToConstant: 118),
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


private final class WeeklyUsageChart: NSView {
    private let plan: [QuotaPoint]
    private let usage: WeeklyUsage
    private let language: InterfaceLanguage

    init(plan: [QuotaPoint], usage: WeeklyUsage, language: InterfaceLanguage) {
        self.plan = plan
        self.usage = usage
        self.language = language
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityLabel(language.text("Weekly quota used, plan and actual", "Расход недельного лимита, план и факт"))
        if let latest = usage.points.last {
            setAccessibilityValue(String(format: "%.1f%%", latest.used))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(plan:usage:language:)") }

    override func draw(_ dirtyRect: NSRect) {
        let plot = NSRect(x: 32, y: 20, width: bounds.width - 44, height: 74)
        guard plot.width > 0 else { return }
        let start = usage.reset - WeeklyUsage.duration
        let actualColor = NSColor.systemBlue
        let planColor = NSColor.systemOrange
        let labelStyle: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]

        func position(_ point: QuotaPoint) -> NSPoint {
            NSPoint(x: plot.minX + plot.width * (point.at - start) / WeeklyUsage.duration,
                    y: plot.minY + plot.height * point.used / 100)
        }

        for value in [0.0, 50.0, 100.0] {
            let y = position(QuotaPoint(at: start, used: value)).y
            NSColor.separatorColor.setStroke()
            NSBezierPath.strokeLine(from: NSPoint(x: plot.minX, y: y), to: NSPoint(x: plot.maxX, y: y))
            let label = "\(Int(value))%" as NSString
            label.draw(at: NSPoint(x: plot.minX - label.size(withAttributes: labelStyle).width - 4, y: y - 6),
                       withAttributes: labelStyle)
        }

        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language == .ru ? "ru_RU" : "en_US")
        formatter.setLocalizedDateFormatFromTemplate("Md")
        var tick = calendar.startOfDay(for: Date(timeIntervalSince1970: start))
        while tick.timeIntervalSince1970 < usage.reset,
              let next = calendar.date(byAdding: .day, value: 1, to: tick) {
            let x = position(QuotaPoint(at: tick.timeIntervalSince1970, used: 0)).x
            let label = formatter.string(from: tick) as NSString
            let halfWidth = label.size(withAttributes: labelStyle).width / 2
            if (plot.minX...plot.maxX).contains(x) {
                NSColor.separatorColor.setStroke()
                NSBezierPath.strokeLine(from: NSPoint(x: x, y: plot.minY), to: NSPoint(x: x, y: plot.maxY))
                label.draw(at: NSPoint(x: x - halfWidth, y: 3), withAttributes: labelStyle)
            }
            tick = next
        }

        let planPath = NSBezierPath()
        if let first = plan.first {
            planPath.move(to: position(first))
            for point in plan.dropFirst() { planPath.line(to: position(point)) }
        }
        planPath.lineWidth = 1.6
        planPath.setLineDash([4, 3], count: 2, phase: 0)
        planColor.setStroke()
        planPath.stroke()

        let actualPath = NSBezierPath()
        actualPath.lineWidth = 2
        actualPath.lineJoinStyle = .round
        for (index, point) in usage.points.enumerated() {
            if index == 0 || point.at - usage.points[index - 1].at > 45 * 60 {
                actualPath.move(to: position(point))
                let dot = position(point)
                actualColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: dot.x - 1.8, y: dot.y - 1.8, width: 3.6, height: 3.6)).fill()
            } else {
                actualPath.line(to: position(point))
            }
        }
        actualColor.setStroke()
        actualPath.stroke()

        for (title, color, x) in [(language.text("Actual", "Факт"), actualColor, plot.minX),
                                  (language.text("Plan", "План"), planColor, plot.minX + 64)] {
            color.setFill()
            NSRect(x: x, y: 108, width: 11, height: 2).fill()
            (title as NSString).draw(at: NSPoint(x: x + 15, y: 103), withAttributes: labelStyle)
        }
        if let latest = usage.points.last {
            formatter.setLocalizedDateFormatFromTemplate("Mdjm")
            let stamp = formatter.string(from: Date(timeIntervalSince1970: latest.at))
            let label = language.text("Last: \(stamp)", "Замер: \(stamp)") as NSString
            label.draw(at: NSPoint(x: plot.maxX - label.size(withAttributes: labelStyle).width, y: 103),
                       withAttributes: labelStyle)
        }
    }
}
