import AppKit

private enum Provider: String, CaseIterable {
    case codex, grok
    var name: String { self == .codex ? "Codex" : "Grok" }
    var key: String { "provider.\(rawValue)" }
}

private struct Reading: Decodable {
    struct Window: Decodable {
        let label: String
        let used: Double
        let resetEpoch: TimeInterval?
        let resetText: String?
        let durationMins: Double?

        func reset(measuredAt: TimeInterval?) -> TimeInterval? {
            resetEpoch ?? measuredAt.flatMap { observed in resetText.flatMap { grokReset($0, measuredAt: observed) } }
        }

        func pace(measuredAt: TimeInterval?, now: TimeInterval) -> Pace {
            Pace.estimate(used: used, reset: reset(measuredAt: measuredAt), duration: durationMins.map { $0 * 60 }, now: now)
        }
    }
    let windows: [Window]?
    let measuredAt: TimeInterval?
    let error: String?
}

private func read(_ provider: Provider) -> Reading {
    let failure = Reading(windows: nil, measuredAt: nil, error: "Не удалось запустить проверку CLI")
    guard let helper = Bundle.main.url(forResource: "usage", withExtension: "py") else { return failure }
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    task.arguments = [helper.path, provider.rawValue]
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    do { try task.run() } catch { return failure }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { return failure }
    return (try? JSONDecoder().decode(Reading.self, from: data)) ?? failure
}

private final class MenuBar: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var successes: [Provider: Reading] = [:]
    private var errors: [Provider: String] = [:]
    private var pending: Set<Provider> = []
    private var timer: Timer?
    private var trackingMenu = false

    private func isOn(_ provider: Provider) -> Bool { UserDefaults.standard.bool(forKey: provider.key) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        status.menu = menu
        update()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        update()
        trackingMenu = true
    }

    func menuDidClose(_ menu: NSMenu) {
        trackingMenu = false
        update()
    }

    private func refresh() {
        for provider in Provider.allCases where isOn(provider) { refresh(provider) }
    }

    private func refresh(_ provider: Provider) {
        guard pending.insert(provider).inserted else { return }
        update()
        DispatchQueue.global(qos: .utility).async {
            let reading = read(provider)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending.remove(provider)
                if self.isOn(provider) {
                    if let error = reading.error {
                        self.errors[provider] = error
                    } else {
                        self.errors[provider] = nil
                        self.successes[provider] = reading
                    }
                }
                self.update()
            }
        }
    }

    @objc private func refreshAction() { refresh() }

    @objc private func toggle(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let provider = Provider(rawValue: id) else { return }
        let enable = !isOn(provider)
        UserDefaults.standard.set(enable, forKey: provider.key)
        successes[provider] = nil
        errors[provider] = nil
        if enable { refresh(provider) }
        update()
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func info(_ title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }

    private func action(_ title: String, selector: Selector, shortcut: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: shortcut)
        item.target = self
        menu.addItem(item)
        return item
    }

    private func percent(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0...1))))%"
    }

    private struct Badge {
        let name: String
        let number: String
        let pace: Pace
    }

    private func badge(_ provider: Provider, now: TimeInterval) -> Badge {
        guard let reading = successes[provider], let windows = reading.windows, !windows.isEmpty else {
            return Badge(name: provider.name, number: pending.contains(provider) ? "…" : "—", pace: .unknown)
        }
        let isStale = stale(provider)
        let choices = windows.map { (window: $0, pace: isStale ? .unknown : $0.pace(measuredAt: reading.measuredAt, now: now)) }
        let chosen = choices.max { a, b in
            a.pace == b.pace ? a.window.used < b.window.used : a.pace.rawValue < b.pace.rawValue
        }!
        // Don't promise enough quota if any active window has no usable reset time.
        let pace = chosen.pace == .safe && choices.contains(where: { $0.pace == .unknown }) ? .unknown : chosen.pace
        return Badge(name: provider.name, number: "\(isStale ? "~" : "")\(Int(chosen.window.used.rounded()))%", pace: pace)
    }

    private func badgeIcon(_ selected: [Badge]) -> NSImage {
        let badges = selected.isEmpty ? [Badge(name: "AI", number: "—", pace: .unknown)] : selected
        let width = CGFloat(badges.count * 36 + (badges.count - 1) * 3)
        let image = NSImage(size: NSSize(width: width, height: 20), flipped: false) { _ in
            for (index, badge) in badges.enumerated() {
                let x = CGFloat(index * 39)
                let outline = NSBezierPath(roundedRect: NSRect(x: x + 0.5, y: 0.5, width: 35, height: 19),
                                           xRadius: 4, yRadius: 4)
                let fill: NSColor
                switch badge.pace {
                case .safe: fill = NSColor(srgbRed: 0.08, green: 0.42, blue: 0.25, alpha: 1)
                case .close: fill = NSColor(srgbRed: 0.59, green: 0.34, blue: 0.02, alpha: 1)
                case .risk: fill = NSColor(srgbRed: 0.66, green: 0.16, blue: 0.20, alpha: 1)
                case .unknown: fill = NSColor(srgbRed: 0.32, green: 0.34, blue: 0.37, alpha: 1)
                }
                fill.setFill()
                outline.fill()
                let title = NSAttributedString(string: badge.name.uppercased(), attributes: [
                    .font: NSFont.systemFont(ofSize: 6, weight: .bold), .foregroundColor: NSColor.white,
                ])
                let number = NSAttributedString(string: badge.number, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white,
                ])
                title.draw(at: NSPoint(x: x + (36 - title.size().width) / 2, y: 11))
                number.draw(at: NSPoint(x: x + (36 - number.size().width) / 2, y: 1))
            }
            return true
        }
        return image
    }

    private func stale(_ provider: Provider) -> Bool {
        guard let reading = successes[provider] else { return false }
        return errors[provider] != nil || (reading.measuredAt.map { Date().timeIntervalSince1970 - $0 > 20 * 60 } ?? true)
            || reading.windows?.contains(where: { ($0.reset(measuredAt: reading.measuredAt) ?? .infinity) <= Date().timeIntervalSince1970 }) == true
    }

    private func update() {
        let selected = Provider.allCases.filter(isOn)
        let now = Date().timeIntervalSince1970
        let badges = selected.map { badge($0, now: now) }
        let summary = badges.map { "\($0.name) \($0.number), \($0.pace.description)" }.joined(separator: " · ")
        status.button?.image = badgeIcon(badges)
        status.button?.imagePosition = .imageOnly
        status.button?.setAccessibilityLabel(summary.isEmpty ? "AI Usage Bar" : summary)
        status.button?.toolTip = summary.isEmpty ? "AI Usage Bar — выберите подписки" : "Использовано: \(summary)"
        guard !trackingMenu else { return }
        menu.removeAllItems()
        if selected.isEmpty { info("Выберите подписки ниже") }
        for provider in selected {
            info("\(provider.name) — использовано")
            if let reading = successes[provider] {
                for window in reading.windows ?? [] {
                    let timestamp = window.reset(measuredAt: reading.measuredAt)
                    let reset = timestamp.map {
                        Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .shortened)
                    } ?? window.resetText
                    info("  \(window.label): \(percent(window.used))" + (reset.map { " · сброс \($0)" } ?? ""))
                    if !stale(provider), let timestamp, timestamp > now {
                        let left = DateComponentsFormatter()
                        left.allowedUnits = [.day, .hour, .minute]
                        left.unitsStyle = .abbreviated
                        left.maximumUnitCount = 2
                        let remaining = left.string(from: max(60, timestamp - now)) ?? "—"
                        info("    Осталось \(remaining) · \(window.pace(measuredAt: reading.measuredAt, now: now).description)")
                    }
                }
                if let measured = reading.measuredAt {
                    let shortDate = Date(timeIntervalSince1970: measured).formatted(date: .abbreviated, time: .shortened)
                    info("  \(stale(provider) ? "Старые данные: " : "Замер: ")\(shortDate)")
                }
            }
            if pending.contains(provider) { info("  Обновляется…") }
            if let error = errors[provider] { info("  \(error)") }
        }
        menu.addItem(.separator())
        _ = action("Обновить", selector: #selector(refreshAction), shortcut: "r")
        menu.items.last?.isEnabled = !selected.isEmpty
        menu.addItem(.separator())
        info("Подписки")
        for provider in Provider.allCases {
            let item = action(provider.name, selector: #selector(toggle(_:)))
            item.representedObject = provider.rawValue
            item.state = isOn(provider) ? .on : .off
        }
        menu.addItem(.separator())
        _ = action("Выйти", selector: #selector(quit), shortcut: "q")
    }
}

@main
private enum AIUsageBar {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = MenuBar()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
