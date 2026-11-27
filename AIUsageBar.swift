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
        var isWeekly: Bool { durationMins == 10080 }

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
    private let preferences: MenuPreferences
    private let clock: () -> TimeInterval
    private lazy var displayEpoch = clock()
    private lazy var language = preferences.language()
    private lazy var workLedger = preferences.workLedger()
    private let loginItem = SMAppService.mainApp
    private let loginLog = Logger(subsystem: "app.aiusagebar.macos", category: "login")
    private var loginChangeFailed = false

    init(preferences: MenuPreferences = MenuPreferences(), clock: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }) {
        self.preferences = preferences
        self.clock = clock
        super.init()
    }

    private var installed: Bool {
        let parent = Bundle.main.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
        let userApplications = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        return [URL(fileURLWithPath: "/Applications"), userApplications]
            .contains { $0.resolvingSymlinksInPath().path == parent.path }
    }

    private func t(_ en: String, _ ru: String) -> String { language.text(en, ru) }
    private var weekendFraction: Double { Double(preferences.weekendPercent) / 100 }

    private func isOn(_ provider: Provider) -> Bool { preferences.storage.bool(forKey: provider.key) }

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
        scheduleDisplayUpdates()
    }

    private func scheduleDisplayUpdates() {
        displayTimer?.invalidate()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.update() }
        RunLoop.main.add(timer, forMode: .common)
        displayTimer = timer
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
        preferences.storage.set(enable, forKey: provider.key)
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

    @objc private func chooseBadgeMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let choice = BadgeMode(rawValue: raw) else { return }
        preferences.chooseBadgeMode(choice)
        restartBadgeRotation()
    }

    @objc private func chooseBadgeInterval(_ sender: NSMenuItem) {
        preferences.chooseBadgeInterval(sender.tag)
        restartBadgeRotation()
    }

    private func restartBadgeRotation() {
        displayEpoch = clock()
        if displayTimer != nil { scheduleDisplayUpdates() }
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

    private func info(_ title: String, in destination: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        destination.addItem(item)
    }

    private func action(_ title: String, selector: Selector, shortcut: String = "", in destination: NSMenu? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: shortcut)
        item.target = self
        (destination ?? menu).addItem(item)
        return item
    }

    private func percent(_ value: Double) -> String {
        "\(value.formatted(.number.locale(language.locale).precision(.fractionLength(0...1))))%"
    }

    private struct Badge {
        let name: String
        let number: String
        let pace: Pace
        var mark: String? = nil
        var quota: BadgeQuota = .weekly
        var work: WorkSignal = .none
        var window: Reading.Window? = nil
    }

    private func badge(_ provider: Provider, quota: BadgeQuota, now: TimeInterval) -> Badge {
        let mark = quota == .daily ? t("D", "Д") : t("W", "Н")
        guard let reading = successes[provider], let windows = reading.windows, !windows.isEmpty else {
            return Badge(name: provider.name, number: pending.contains(provider) ? "…" : "—", pace: .unknown, mark: mark, quota: quota)
        }
        let isStale = stale(provider, now: now)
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
        var number = "—"
        if let weekly = windows.first(where: \.isWeekly) {
            if quota == .weekly {
                number = "\(isStale ? "~" : "")\(Int(weekly.used.rounded()))%"
            } else if !isStale, let remaining = dailyBadgeRemaining(provider, window: weekly, reading: reading, now: now) {
                let rounded = remaining.rounded()
                number = remaining < 0 && rounded == 0 ? "−<1%"
                    : "\(rounded.formatted(.number.locale(language.locale).grouping(.never).precision(.fractionLength(0))))%"
            }
        }
        return Badge(name: provider.name, number: number, pace: pace, mark: mark, quota: quota, work: work, window: chosen.window)
    }

    private func dailyBadgeRemaining(_ provider: Provider, window: Reading.Window, reading: Reading, now: TimeInterval) -> Double? {
        if let progress = workProgress(provider, window: window, reading: reading, now: now) {
            return progress.dayRemainingPercent
        }
        // A fresh pre-work reading can show an unstarted plan, but must not seed the workday ledger.
        let schedule = preferences.workSchedule
        let calendar = Calendar.current
        let today = Date(timeIntervalSince1970: now)
        guard let sample = workSample(window, reading), sample.at <= now,
              let workStart = schedule.start(on: today, calendar: calendar), sample.at < workStart else { return nil }
        let dayStart = max(calendar.startOfDay(for: today).timeIntervalSince1970, sample.reset - sample.duration)
        guard let plan = schedule.budgetToday(used: sample.used, reset: sample.reset, duration: sample.duration,
                                              from: dayStart, weekendFraction: weekendFraction, calendar: calendar), plan > 0 else { return nil }
        return 100
    }

    private func badgeIcon(_ selected: [Badge]) -> NSImage {
        let badges = selected.isEmpty ? [Badge(name: "AI", number: "—", pace: .unknown)] : selected
        let numberAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white,
        ]
        let numbers = badges.map { NSAttributedString(string: $0.number, attributes: numberAttributes) }
        let widths = numbers.map { max(36, ceil($0.size().width) + 6) }
        let width = widths.reduce(0, +) + CGFloat((badges.count - 1) * 3)
        let image = NSImage(size: NSSize(width: width, height: 20), flipped: false) { _ in
            var x: CGFloat = 0
            for (index, badge) in badges.enumerated() {
                let badgeWidth = widths[index]
                let outline = NSBezierPath(roundedRect: NSRect(x: x + 0.5, y: 0.5, width: badgeWidth - 1, height: 19),
                                           xRadius: 4, yRadius: 4)
                let fill: NSColor
                switch (badge.quota, badge.pace) {
                case (.daily, .safe): fill = NSColor(srgbRed: 0.02, green: 0.47, blue: 0.43, alpha: 1)
                case (.daily, .close): fill = NSColor(srgbRed: 0.52, green: 0.41, blue: 0.04, alpha: 1)
                case (.daily, .risk): fill = NSColor(srgbRed: 0.57, green: 0.13, blue: 0.37, alpha: 1)
                case (.weekly, .safe): fill = NSColor(srgbRed: 0.08, green: 0.42, blue: 0.25, alpha: 1)
                case (.weekly, .close): fill = NSColor(srgbRed: 0.64, green: 0.29, blue: 0.05, alpha: 1)
                case (.weekly, .risk): fill = NSColor(srgbRed: 0.66, green: 0.16, blue: 0.20, alpha: 1)
                case (_, .unknown): fill = NSColor(srgbRed: 0.32, green: 0.34, blue: 0.37, alpha: 1)
                }
                fill.setFill()
                outline.fill()
                if badge.work == .dailyExceeded {
                    NSColor(srgbRed: 1, green: 0.33, blue: 0.35, alpha: 1).setStroke()
                    outline.lineWidth = 2
                    outline.stroke()
                } else if badge.work == .segmentAhead {
                    NSColor(srgbRed: 0.40, green: 0.77, blue: 1, alpha: 1).setFill()
                    NSBezierPath(ovalIn: NSRect(x: x + badgeWidth - 7, y: 13, width: 4, height: 4)).fill()
                }
                let caption = badge.mark.map { "\(badge.name.uppercased()) \($0)" } ?? badge.name.uppercased()
                let title = NSAttributedString(string: caption, attributes: [
                    .font: NSFont.systemFont(ofSize: 6, weight: .bold), .foregroundColor: NSColor.white,
                ])
                let number = numbers[index]
                title.draw(at: NSPoint(x: x + (badgeWidth - title.size().width) / 2, y: 11))
                number.draw(at: NSPoint(x: x + (badgeWidth - number.size().width) / 2, y: 1))
                x += badgeWidth + 3
            }
            return true
        }
        return image
    }

    private func stale(_ provider: Provider, now: TimeInterval) -> Bool {
        guard let reading = successes[provider] else { return false }
        return errors[provider] != nil || (reading.measuredAt.map { now - $0 > 20 * 60 } ?? true)
            || reading.windows?.contains(where: { ($0.reset(measuredAt: reading.measuredAt) ?? .infinity) <= now }) == true
    }

    private func update() {
        let selected = Provider.allCases.filter(isOn)
        let now = clock()
        let quota = preferences.badgeQuota(elapsed: now - displayEpoch)
        let metric = quota == .daily ? t("Daily budget left", "Остаток дневной нормы") : t("Weekly quota used", "Расход недельного лимита")
        let badges = selected.map { badge($0, quota: quota, now: now) }
        let summary = badges.map {
            let base = "\($0.name) — \(metric): \($0.number), \(language.forecast($0.pace))"
            return workLabel($0.work).map { "\(base), \($0)" } ?? base
        }.joined(separator: " · ")
        status.button?.image = badgeIcon(badges)
        status.button?.imagePosition = .imageOnly
        status.button?.setAccessibilityLabel(summary.isEmpty ? "AI Usage Bar" : summary)
        status.button?.toolTip = summary.isEmpty ? t("AI Usage Bar — choose subscriptions", "AI Usage Bar — выберите подписки") : summary
        guard !trackingMenu else { return }
        menu.removeAllItems()
        if selected.isEmpty { info(t("Choose subscriptions in Settings", "Выберите подписки в настройках"), in: menu) }
        for (provider, badge) in zip(selected, badges) {
            addCard(overview(provider, badge: badge, now: now), to: menu)
            let details = NSMenu()
            addCard(providerDetails(provider, now: now), to: details)
            addSubmenu(t("\(provider.name) details", "\(provider.name) — подробнее"), details, to: menu)
        }
        menu.addItem(.separator())
        action(t("Refresh", "Обновить"), selector: #selector(refreshAction), shortcut: "r").isEnabled = !selected.isEmpty
        addSubmenu(t("Settings", "Настройки"), settingsMenu(), to: menu)
        menu.addItem(.separator())
        _ = action(t("Quit", "Выйти"), selector: #selector(quit), shortcut: "q")
    }

    private func addCard(_ card: MenuUsageCard, to destination: NSMenu) {
        let item = NSMenuItem()
        item.view = card.sizedForMenu()
        destination.addItem(item)
    }

    private func addSubmenu(_ title: String, _ submenu: NSMenu, to destination: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        destination.addItem(item)
    }

    private func overview(_ provider: Provider, badge: Badge, now: TimeInterval) -> MenuUsageCard {
        let card = MenuUsageCard()
        if let window = badge.window, let reading = successes[provider] {
            let name = "\(provider.name) · \(language.window(kind: window.kind, minutes: window.durationMins))"
            let fresh = !stale(provider, now: now)
            card.addWindow(name, percent: fresh ? percent(window.used) : "~\(percent(window.used))", used: window.used, pace: badge.pace)
            if fresh {
                if let weekly = reading.windows?.first(where: \.isWeekly) {
                    let left = percent(100 - weekly.used)
                    card.addText(t("Weekly quota left: \(left)", "Недельный лимит: осталось \(left)"), prominent: true)
                }
                let allowances = (reading.windows ?? []).compactMap { entry in
                    todayRemaining(provider, window: entry, reading: reading, now: now).map { (value: $0, weekly: entry.isWeekly) }
                }
                if let allowance = allowances.min(by: { $0.value < $1.value }) {
                    card.addText(language.todayPlanLeft(allowancePercent(allowance.value), weekly: allowance.weekly))
                } else if let reset = window.reset(measuredAt: reading.measuredAt), reset > now,
                          let duration = window.duration, !Pace.usesDailyBudget(duration) {
                    let value = percent(100 - window.used)
                    card.addText(t("Available until reset: \(value)", "Доступно до сброса: \(value)"))
                }
            } else {
                card.addText(t("Stale data", "Устаревшие данные"))
            }
            if let label = workLabel(badge.work) {
                card.addText(label, tint: badge.work == .dailyExceeded ? .systemRed : .systemBlue)
            } else if badge.pace == .risk || badge.pace == .close {
                card.addText(language.forecast(badge.pace))
            }
        } else {
            card.addText(provider.name, prominent: true)
            card.addText(pending.contains(provider) ? t("Refreshing…", "Обновляется…") : t("No usage data", "Нет данных о расходе"))
        }
        return card
    }

    private func providerDetails(_ provider: Provider, now: TimeInterval) -> MenuUsageCard {
            let card = MenuUsageCard()
            card.addText(t("\(provider.name) — usage", "\(provider.name) — расход"), prominent: true)
            if let reading = successes[provider] {
                let isStale = stale(provider, now: now)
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
                            addWorkProgress(progress, to: card, weekly: window.isWeekly)
                        } else if let today = todayRemaining(provider, window: window, reading: reading, now: now) {
                            card.addText(language.todayPlanLeft(allowancePercent(today), weekly: window.isWeekly), prominent: true)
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
                addCodexReset(to: card, reading: reading, now: now, isStale: stale(provider, now: now))
            } else if provider == .grok, successes[provider] != nil {
                card.addText(t("Manual reset: not reported by Grok", "Ручной сброс: Grok не сообщает"), subdued: true)
            }
            if pending.contains(provider) { card.addText(t("Refreshing…", "Обновляется…")) }
            if let error = errors[provider] { card.addText(language.failure(error, provider: provider.rawValue)) }
            return card
    }

    private func settingsMenu() -> NSMenu {
        let settings = NSMenu()
        settings.autoenablesItems = false
        info(t("Subscriptions", "Подписки"), in: settings)
        for provider in Provider.allCases {
            let item = action(provider.name, selector: #selector(toggle(_:)), in: settings)
            item.representedObject = provider.rawValue
            item.state = isOn(provider) ? .on : .off
        }
        settings.addItem(.separator())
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
        settings.addItem(languageItem)

        let displayMenu = NSMenu()
        for mode in BadgeMode.allCases {
            let item = action(language.badgeModeName(mode), selector: #selector(chooseBadgeMode(_:)), in: displayMenu)
            item.representedObject = mode.rawValue
            item.state = preferences.badgeMode == mode ? .on : .off
        }
        displayMenu.addItem(.separator())
        let minutes = preferences.badgeInterval
        displayMenu.addItem(workPicker(t("Switch every \(minutes) min", "Переключать каждые \(minutes) мин"),
                                       options: MenuPreferences.badgeIntervalOptions, current: minutes,
                                       selector: #selector(chooseBadgeInterval(_:)), title: { t("\($0) min", "\($0) мин") }))
        addSubmenu(t("Menu bar display", "Отображение в строке меню"), displayMenu, to: settings)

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
        settings.addItem(weekendItem)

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
        settings.addItem(workItem)

        let state = loginItem.status
        let login = action(t("Launch at Login", "Запускать при входе в macOS"), selector: #selector(toggleLoginItem), in: settings)
        login.isEnabled = installed
        login.state = !installed ? .off : state == .enabled ? .on : state == .requiresApproval ? .mixed : .off
        if !installed {
            info(t("Install the app to enable this setting", "Для автозапуска установите приложение"), in: settings)
        } else if state == .requiresApproval || loginChangeFailed {
            info(state == .requiresApproval ? t("macOS approval required", "Нужно разрешение macOS")
                : t("Could not change the login item", "Не удалось изменить автозапуск"), in: settings)
            _ = action(t("Open Login Items Settings…", "Открыть настройки объектов входа…"), selector: #selector(openLoginSettings), in: settings)
        }
        return settings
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

    private func todayRemaining(_ provider: Provider, window: Reading.Window, reading: Reading, now: TimeInterval) -> Double? {
        workProgress(provider, window: window, reading: reading, now: now)?.dayRemaining
            ?? preferences.workSchedule.budgetToday(used: window.used, reset: window.reset(measuredAt: reading.measuredAt),
                                                    duration: window.duration, from: now, weekendFraction: weekendFraction)
    }

    private func allowancePercent(_ value: Double) -> String {
        value > 0 && value < 0.1 ? "<\(percent(0.1))" : percent(value)
    }

    private func addWorkProgress(_ progress: WorkProgress, to card: MenuUsageCard, weekly: Bool) {
        let used = percent(progress.dayUsed)
        let limit = percent(progress.dayLimit)
        let since = formatTime(progress.baselineAt)
        card.addText(language.todayPlanLeft(allowancePercent(progress.dayRemaining), weekly: weekly), prominent: true)
        card.addText(language.todayPlanBudget(limit, weekly: weekly))
        card.addText(language.todayPlanUsage(used, since: since))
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

#if MENU_SMOKE
@MainActor func menuSmokeFixture(storage: UserDefaults) -> (NSMenu, AnyObject) {
    MenuBar.smokeFixture(storage: storage)
}

@MainActor func badgeSmokeFixture(storage: UserDefaults) -> (NSMenu, NSStatusBarButton, (TimeInterval, Double?) -> Void) {
    MenuBar.badgeSmokeFixture(storage: storage)
}

extension MenuBar {
    fileprivate static func smokeFixture(storage: UserDefaults) -> (NSMenu, AnyObject) {
        let delegate = MenuBar(preferences: MenuPreferences(storage: storage))
        delegate.language = .en
        storage.set(true, forKey: Provider.codex.key)
        let now = Date().timeIntervalSince1970
        delegate.successes[.codex] = Reading(windows: [.init(kind: "primary", used: 65, resetEpoch: now + 3600,
                                                          resetText: nil, durationMins: 300)],
                                             measuredAt: now, errorCode: nil,
                                             resetCredits: .init(availableCount: 1, deadlines: [now + 7200], noExpiryCount: 0))
        delegate.update()
        return (delegate.menu, delegate)
    }

    fileprivate static func badgeSmokeFixture(storage: UserDefaults) -> (NSMenu, NSStatusBarButton, (TimeInterval, Double?) -> Void) {
        let calendar = Calendar.current
        let opening = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 9))!
        let reset = calendar.date(byAdding: .day, value: 5, to: calendar.startOfDay(for: opening))!.timeIntervalSince1970
        var now = opening.timeIntervalSince1970
        let delegate = MenuBar(preferences: MenuPreferences(storage: storage), clock: { now })
        delegate.language = .en
        storage.set(true, forKey: Provider.codex.key)
        return (delegate.menu, delegate.status.button!, { elapsed, used in
            now = opening.timeIntervalSince1970 + elapsed
            if let used {
                let reading = Reading(windows: [
                    .init(kind: "primary", used: 65, resetEpoch: now + 3600, resetText: nil, durationMins: 300),
                    .init(kind: "secondary", used: used, resetEpoch: reset, resetText: nil, durationMins: 10080),
                ], measuredAt: now, errorCode: nil, resetCredits: nil)
                delegate.successes[.codex] = reading
                delegate.observeWork(.codex, reading: reading)
            }
            delegate.update()
        })
    }
}
#else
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
#endif
