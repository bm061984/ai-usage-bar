import AppKit
import OSLog
import ServiceManagement

private enum Provider: String, CaseIterable {
    case codex, grok
    var name: String { self == .codex ? "Codex" : "Grok" }
    var key: String { "provider.\(rawValue)" }
}

private struct Reading: Decodable {
    struct Window: Decodable {
        let kind: String
        let used: Double
        let resetEpoch: TimeInterval?
        let resetText: String?
        let durationMins: Double?

        func reset(measuredAt: TimeInterval?) -> TimeInterval? {
            resetEpoch ?? measuredAt.flatMap { observed in resetText.flatMap { grokReset($0, measuredAt: observed) } }
        }

        var duration: TimeInterval? { durationMins.map { $0 * 60 } }

        func pace(measuredAt: TimeInterval?, now: TimeInterval, weekendFraction: Double) -> Pace {
            Pace.estimate(used: used, reset: reset(measuredAt: measuredAt), duration: duration,
                          now: now, weekendFraction: weekendFraction)
        }
    }
    let windows: [Window]?
    let measuredAt: TimeInterval?
    let errorCode: String?
    let resetCredits: ResetCredits?

    struct ResetCredits: Decodable {
        let availableCount: Int
        let deadlines: [TimeInterval]
        let noExpiryCount: Int
    }
}

private func read(_ provider: Provider) -> Reading {
    let failure = Reading(windows: nil, measuredAt: nil, errorCode: "read_failed", resetCredits: nil)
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
    private var displayTimer: Timer?
    private var trackingMenu = false
    private let preferences = MenuPreferences()
    private lazy var language = preferences.language()
    private lazy var workLedger = preferences.workLedger()
    private let loginItem = SMAppService.mainApp
    private let loginLog = Logger(subsystem: "app.aiusagebar.macos", category: "login")
    private var loginChangeFailed = false

    private var installed: Bool {
        let parent = Bundle.main.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
        let userApplications = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        return [URL(fileURLWithPath: "/Applications"), userApplications]
            .contains { $0.resolvingSymlinksInPath().path == parent.path }
    }

    private func t(_ en: String, _ ru: String) -> String { language.text(en, ru) }
    private var weekendFraction: Double { Double(preferences.weekendPercent) / 100 }

    private func isOn(_ provider: Provider) -> Bool { UserDefaults.standard.bool(forKey: provider.key) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        status.menu = menu
        if installed {
            let state = loginItem.status
            if preferences.shouldRegisterAtFirstLaunch(state) { setLoginItem(true) }
            if state == .enabled || state == .requiresApproval { preferences.recordLoginSetup() }
        }
        update()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        displayTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.update() }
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
                    if let error = reading.errorCode {
                        self.errors[provider] = error
                    } else {
                        self.errors[provider] = nil
                        self.successes[provider] = reading
                        self.observeWork(provider, reading: reading)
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

    @objc private func chooseLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let choice = InterfaceLanguage(rawValue: raw) else { return }
        preferences.choose(choice)
        language = choice
        update()
    }

    @objc private func chooseWeekendBudget(_ sender: NSMenuItem) {
        preferences.chooseWeekendPercent(sender.tag)
        update()
    }

    @objc private func chooseWorkStart(_ sender: NSMenuItem) {
        preferences.chooseWorkStart(sender.tag)
        refresh()
        update()
    }

    @objc private func chooseWorkHours(_ sender: NSMenuItem) {
        preferences.chooseWorkHours(sender.tag)
        refresh()
        update()
    }

    private func workSample(_ window: Reading.Window, _ reading: Reading) -> WorkSample? {
        guard let at = reading.measuredAt, let reset = window.reset(measuredAt: at), let duration = window.duration,
              Pace.usesDailyBudget(duration) else { return nil }
        return WorkSample(used: window.used, at: at, reset: reset, duration: duration)
    }

    private func observeWork(_ provider: Provider, reading: Reading) {
        for window in reading.windows ?? [] {
            guard let sample = workSample(window, reading) else { continue }
            workLedger.observe("\(provider.rawValue).\(window.kind)", sample: sample, schedule: preferences.workSchedule)
        }
        preferences.storeWorkLedger(workLedger)
    }

    private func workProgress(_ provider: Provider, window: Reading.Window, reading: Reading, now: TimeInterval) -> WorkProgress? {
        guard let sample = workSample(window, reading) else { return nil }
        return workLedger.progress("\(provider.rawValue).\(window.kind)", sample: sample, now: now,
                                   schedule: preferences.workSchedule, weekendFraction: weekendFraction)
    }

    @objc private func toggleLoginItem() {
        let state = loginItem.status
        setLoginItem(state != .enabled && state != .requiresApproval)
        update()
    }

    @objc private func openLoginSettings() { SMAppService.openSystemSettingsLoginItems() }

    private func setLoginItem(_ enabled: Bool) {
        guard installed else { return }
        do {
            if enabled { try loginItem.register() } else { try loginItem.unregister() }
            preferences.recordLoginSetup()
            let state = loginItem.status
            loginChangeFailed = enabled ? state != .enabled && state != .requiresApproval : state == .enabled || state == .requiresApproval
            loginLog.info("Login item requested: \(enabled, privacy: .public); status: \(state.rawValue, privacy: .public)")
        } catch {
            loginChangeFailed = true
            let details = error as NSError
            loginLog.error("Login item change failed: \(details.domain, privacy: .public) \(details.code, privacy: .public)")
        }
    }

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
        "\(value.formatted(.number.locale(language.locale).precision(.fractionLength(0...1))))%"
    }

    private struct Badge {
        let name: String
        let number: String
        let pace: Pace
        var work: WorkSignal = .none
    }

    private func badge(_ provider: Provider, now: TimeInterval) -> Badge {
        guard let reading = successes[provider], let windows = reading.windows, !windows.isEmpty else {
            return Badge(name: provider.name, number: pending.contains(provider) ? "…" : "—", pace: .unknown)
        }
        let isStale = stale(provider)
        let choices = windows.map {
            (window: $0, pace: isStale ? .unknown : $0.pace(measuredAt: reading.measuredAt, now: now, weekendFraction: weekendFraction))
        }
        let chosen = choices.max { a, b in
            a.pace == b.pace ? a.window.used < b.window.used : a.pace.rawValue < b.pace.rawValue
        }!
        // Don't promise enough quota if any active window has no usable reset time.
        let pace = chosen.pace == .safe && choices.contains(where: { $0.pace == .unknown }) ? .unknown : chosen.pace
        let work: WorkSignal = isStale ? .none : windows.compactMap {
            workProgress(provider, window: $0, reading: reading, now: now)?.signal
        }.max() ?? .none
        return Badge(name: provider.name, number: "\(isStale ? "~" : "")\(Int(chosen.window.used.rounded()))%", pace: pace, work: work)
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
                if badge.work == .dailyExceeded {
                    NSColor(srgbRed: 1, green: 0.33, blue: 0.35, alpha: 1).setStroke()
                    outline.lineWidth = 2
                    outline.stroke()
                } else if badge.work == .segmentAhead {
                    NSColor(srgbRed: 0.40, green: 0.77, blue: 1, alpha: 1).setFill()
                    NSBezierPath(ovalIn: NSRect(x: x + 29, y: 13, width: 5, height: 5)).fill()
                }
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
        let summary = badges.map {
            let base = "\($0.name) \($0.number), \(language.forecast($0.pace))"
            return workLabel($0.work).map { "\(base), \($0)" } ?? base
        }.joined(separator: " · ")
        status.button?.image = badgeIcon(badges)
        status.button?.imagePosition = .imageOnly
        status.button?.setAccessibilityLabel(summary.isEmpty ? "AI Usage Bar" : summary)
        status.button?.toolTip = summary.isEmpty ? t("AI Usage Bar — choose subscriptions", "AI Usage Bar — выберите подписки")
            : t("Used: \(summary)", "Использовано: \(summary)")
        guard !trackingMenu else { return }
        menu.removeAllItems()
        if selected.isEmpty { info(t("Choose subscriptions below", "Выберите подписки ниже")) }
        for provider in selected {
            let card = MenuUsageCard()
            card.addText(t("\(provider.name) — usage", "\(provider.name) — расход"), prominent: true)
            if let reading = successes[provider] {
                let isStale = stale(provider)
                for window in reading.windows ?? [] {
                    let timestamp = window.reset(measuredAt: reading.measuredAt)
                    let pace: Pace = isStale ? .unknown
                        : window.pace(measuredAt: reading.measuredAt, now: now, weekendFraction: weekendFraction)
                    card.addWindow(language.window(kind: window.kind, minutes: window.durationMins),
                                   percent: percent(window.used), used: window.used, pace: pace)
                    if let timestamp {
                        let reset = formatDate(timestamp)
                        card.addText(t("Resets: \(reset)", "Сброс: \(reset)"))
                    }
                    if !isStale, let timestamp, timestamp > now {
                        if let progress = workProgress(provider, window: window, reading: reading, now: now) {
                            addWorkProgress(progress, to: card)
                        } else if let today = Pace.availableToday(used: window.used, reset: timestamp, duration: window.duration,
                                                           now: now, weekendFraction: weekendFraction) {
                            let value = today > 0 && today < 0.1 ? "<\(percent(0.1))" : percent(today)
                            card.addText(t("Planned for the rest of today: \(value)", "На остаток дня по плану: \(value)"), prominent: true)
                        } else if let duration = window.duration, duration < 7 * 86_400 {
                            let value = percent(100 - window.used)
                            card.addText(t("Available until reset: \(value)", "Доступно до сброса: \(value)"), prominent: true)
                        }
                        let left = DateComponentsFormatter()
                        var calendar = Calendar.current
                        calendar.locale = language.locale
                        left.calendar = calendar
                        left.allowedUnits = [.day, .hour, .minute]
                        left.unitsStyle = .abbreviated
                        left.maximumUnitCount = 2
                        let remaining = timestamp - now < 60 ? t("<1 min", "<1 мин") : (left.string(from: timestamp - now) ?? "—")
                        card.addText(t("Time left: \(remaining)", "До сброса: \(remaining)"))
                    }
                    card.addText(language.forecast(pace), prominent: pace == .risk || pace == .close)
                }
                if let measured = reading.measuredAt {
                    let date = formatDate(measured)
                    card.addText(isStale ? t("Stale data: \(date)", "Старые данные: \(date)") : t("Updated: \(date)", "Замер: \(date)"), subdued: !isStale)
                }
            }
            if provider == .codex, let reading = successes[provider] {
                addCodexReset(to: card, reading: reading, now: now, isStale: stale(provider))
            } else if provider == .grok, successes[provider] != nil {
                card.addText(t("Manual reset: not reported by Grok", "Ручной сброс: Grok не сообщает"), subdued: true)
            }
            if pending.contains(provider) { card.addText(t("Refreshing…", "Обновляется…")) }
            if let error = errors[provider] { card.addText(language.failure(error, provider: provider.rawValue)) }
            let item = NSMenuItem()
            item.view = card.sizedForMenu()
            menu.addItem(item)
        }
        menu.addItem(.separator())
        _ = action(t("Refresh", "Обновить"), selector: #selector(refreshAction), shortcut: "r")
        menu.items.last?.isEnabled = !selected.isEmpty
        menu.addItem(.separator())
        info(t("Subscriptions", "Подписки"))
        for provider in Provider.allCases {
            let item = action(provider.name, selector: #selector(toggle(_:)))
            item.representedObject = provider.rawValue
            item.state = isOn(provider) ? .on : .off
        }
        menu.addItem(.separator())
        let languageMenu = NSMenu()
        for choice in InterfaceLanguage.allCases {
            let item = NSMenuItem(title: choice.name, action: #selector(chooseLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.rawValue
            item.state = choice == language ? .on : .off
            languageMenu.addItem(item)
        }
        let languageItem = NSMenuItem(title: t("Language", "Язык"), action: nil, keyEquivalent: "")
        languageItem.submenu = languageMenu
        menu.addItem(languageItem)

        let weekendMenu = NSMenu()
        for option in MenuPreferences.weekendOptions {
            let title = t("\(option)% of a weekday", "\(option)% от будней")
            let item = NSMenuItem(title: title, action: #selector(chooseWeekendBudget(_:)), keyEquivalent: "")
            item.target = self
            item.tag = option
            item.state = option == preferences.weekendPercent ? .on : .off
            weekendMenu.addItem(item)
        }
        let amount = preferences.weekendPercent
        let weekendItem = NSMenuItem(title: t("Weekend budget: \(amount)%", "Норма на выходные: \(amount)%"), action: nil, keyEquivalent: "")
        weekendItem.submenu = weekendMenu
        menu.addItem(weekendItem)

        let schedule = preferences.workSchedule
        let workItem = NSMenuItem(title: t("Workday: \(hour(schedule.startHour)), \(schedule.hours) hr",
                                          "Рабочий день: \(hour(schedule.startHour)), \(schedule.hours) ч"),
                                  action: nil, keyEquivalent: "")
        let workMenu = NSMenu()
        workMenu.addItem(workPicker(t("Start time", "Начало"), options: WorkSchedule.startOptions,
                                   current: schedule.startHour, selector: #selector(chooseWorkStart(_:)), title: hour))
        workMenu.addItem(workPicker(t("Duration", "Длительность"), options: WorkSchedule.durationOptions,
                                   current: schedule.hours, selector: #selector(chooseWorkHours(_:)),
                                   title: { t("\($0) hr", "\($0) ч") }))
        workItem.submenu = workMenu
        menu.addItem(workItem)

        let state = loginItem.status
        let login = action(t("Launch at Login", "Запускать при входе в macOS"), selector: #selector(toggleLoginItem))
        login.isEnabled = installed
        login.state = !installed ? .off : state == .enabled ? .on : state == .requiresApproval ? .mixed : .off
        if !installed {
            info(t("Install the app to enable this setting", "Для автозапуска установите приложение"))
        } else if state == .requiresApproval || loginChangeFailed {
            info(state == .requiresApproval ? t("macOS approval required", "Нужно разрешение macOS")
                : t("Could not change the login item", "Не удалось изменить автозапуск"))
            _ = action(t("Open Login Items Settings…", "Открыть настройки объектов входа…"), selector: #selector(openLoginSettings))
        }
        menu.addItem(.separator())
        _ = action(t("Quit", "Выйти"), selector: #selector(quit), shortcut: "q")
    }

    private func addCodexReset(to card: MenuUsageCard, reading: Reading, now: TimeInterval, isStale: Bool) {
        guard !isStale, let credits = reading.resetCredits else {
            card.addText(t("Manual reset: no current data", "Ручной сброс: нет актуальных данных"), subdued: true)
            return
        }
        let activeDeadlines = credits.deadlines.filter { $0 > now }
        let count = credits.availableCount - (credits.deadlines.count - activeDeadlines.count)
        guard count > 0 else {
            card.addText(t("Manual reset: none banked", "Ручной сброс: нет в запасе"))
            return
        }
        card.addText(t("Manual resets banked: \(count)", "Ручных сбросов в запасе: \(count)"), prominent: true)
        if let next = activeDeadlines.first {
            let date = formatDate(next)
            card.addText(t("Next known expiry: \(date)", "Ближайший известный срок: \(date)"))
        } else if credits.noExpiryCount > 0 {
            card.addText(t("Expiry: none for reported resets", "Срок: без ограничения для сбросов с деталями"))
        }
        if count > activeDeadlines.count + credits.noExpiryCount {
            card.addText(t("Not all expiry dates were reported", "Не все сроки действия переданы"), subdued: true)
        }
        if let windows = reading.windows, !windows.isEmpty, windows.allSatisfy({ $0.used <= 20 }) {
            card.addText(t("Not yet usable: usage is at most 20%", "Пока нельзя применить: расход не выше 20%"), subdued: true)
        } else {
            card.addText(t("To use: over 20% spent in a covered window", "Для применения: расход >20% в покрываемом окне"), subdued: true)
        }
    }

    private func hour(_ value: Int) -> String { String(format: "%02d:00", value) }

    private func workPicker(_ name: String, options: [Int], current: Int, selector: Selector,
                            title: (Int) -> String) -> NSMenuItem {
        let parent = NSMenuItem(title: name, action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for value in options {
            let item = NSMenuItem(title: title(value), action: selector, keyEquivalent: "")
            item.target = self
            item.tag = value
            item.state = value == current ? .on : .off
            submenu.addItem(item)
        }
        parent.submenu = submenu
        return parent
    }

    private func workLabel(_ signal: WorkSignal) -> String? {
        switch signal {
        case .none: return nil
        case .segmentAhead: return t("Current block budget exceeded", "Норма текущего отрезка превышена")
        case .dailyExceeded: return t("Daily budget exceeded", "Дневная норма превышена")
        }
    }

    private func addWorkProgress(_ progress: WorkProgress, to card: MenuUsageCard) {
        let used = percent(progress.dayUsed)
        let limit = percent(progress.dayLimit)
        let left = percent(max(0, progress.dayLimit - progress.dayUsed))
        let since = formatTime(progress.baselineAt)
        card.addText(t("Today since \(since): \(used) / \(limit)", "Сегодня с \(since): \(used) / \(limit)"), prominent: true)
        card.addText(t("Daily budget left: \(left)", "Остаток дневной нормы: \(left)"))
        if let segment = progress.segment {
            let end = formatTime(segment.end)
            let range = "\(segment.index)/\(WorkSchedule.segmentCount)"
            let values = "\(percent(segment.used)) / \(percent(segment.limit))"
            card.addText(t("Block \(range) until \(end): \(values)", "Отрезок \(range) до \(end): \(values)"))
        }
        if let label = workLabel(progress.signal) {
            card.addText(label, prominent: true, tint: progress.signal == .dailyExceeded ? .systemRed : .systemBlue)
        }
    }

    private func formatTime(_ timestamp: TimeInterval) -> String {
        Date(timeIntervalSince1970: timestamp).formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: language.locale))
    }

    private func formatDate(_ timestamp: TimeInterval) -> String {
        Date(timeIntervalSince1970: timestamp).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: language.locale))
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
