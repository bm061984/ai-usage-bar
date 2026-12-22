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
    let accountKey: String?

    struct ResetCredits: Decodable {
        let availableCount: Int
        let deadlines: [TimeInterval]
        let noExpiryCount: Int
    }
}

private func runUsageHelper(_ provider: Provider, arguments: [String] = []) -> Data? {
    guard let helper = Bundle.main.url(forResource: "usage", withExtension: "py") else { return nil }
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    task.arguments = [helper.path, provider.rawValue] + arguments
    task.environment = MenuPreferences().quotaEnvironment(for: provider.rawValue, inherited: ProcessInfo.processInfo.environment)
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    do { try task.run() } catch { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    return task.terminationStatus == 0 ? data : nil
}

private func read(_ provider: Provider) -> Reading {
    if let data = runUsageHelper(provider), let reading = try? JSONDecoder().decode(Reading.self, from: data) {
        return reading
    }
    return Reading(windows: nil, measuredAt: nil, errorCode: "read_failed", resetCredits: nil, accountKey: nil)
}

private func cliAvailable(_ provider: Provider) -> Bool {
    runUsageHelper(provider, arguments: ["--check-installed"]) != nil
}

private let appName = "AI Usage Bar"

private final class MenuBar: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var successes: [Provider: Reading] = [:]
    private var errors: [Provider: String] = [:]
    private var pending: Set<Provider> = []
    private var routeRevision: [Provider: Int] = [:]
    private var timer: Timer?
    private var displayTimer: Timer?
    private var wakeRetry: DispatchWorkItem?
    private var trackingMenu = false
    private let preferences: MenuPreferences
    private let clock: () -> TimeInterval
    private let readQuota: (Provider) -> Reading
    private let checkCLI: (Provider) -> Bool
    private var availableProviders: Set<Provider> = [.codex]
    private let wakeRetryDelay: TimeInterval
    private lazy var displayEpoch = clock()
    private lazy var language = preferences.language()
    private lazy var workLedger = preferences.workLedger()
    private lazy var weeklyUsage: [String: WeeklyUsage] = {
        guard let data = preferences.storage.data(forKey: "weeklyUsageHistory") else { return [:] }
        return (try? JSONDecoder().decode([String: WeeklyUsage].self, from: data)) ?? [:]
    }()
    private let loginItem = SMAppService.mainApp
    private let loginLog = Logger(subsystem: "app.aiusagebar.macos", category: "login")
    private let quotaLog = Logger(subsystem: "app.aiusagebar.macos", category: "quota")
    private var loginChangeFailed = false

    init(preferences: MenuPreferences = MenuPreferences(), clock: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 },
         readQuota: @escaping (Provider) -> Reading = read, wakeRetryDelay: TimeInterval = 25,
         checkCLI: @escaping (Provider) -> Bool = cliAvailable) {
        self.preferences = preferences
        self.clock = clock
        self.readQuota = readQuota
        self.wakeRetryDelay = wakeRetryDelay
        self.checkCLI = checkCLI
        super.init()
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        wakeRetry?.cancel()
    }

    private var installed: Bool {
        let parent = Bundle.main.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
        let userApplications = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        return [URL(fileURLWithPath: "/Applications"), userApplications]
            .contains { $0.resolvingSymlinksInPath().path == parent.path }
    }

    private func t(_ en: String, _ ru: String) -> String { language.text(en, ru) }
    private var weekendFraction: Double { Double(preferences.weekendPercent) / 100 }

    private func isAvailable(_ provider: Provider) -> Bool { availableProviders.contains(provider) }

    private func isOn(_ provider: Provider) -> Bool {
        isAvailable(provider) && preferences.storage.bool(forKey: provider.key)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        status.menu = menu
        observeWake()
        if installed {
            let state = loginItem.status
            if preferences.shouldRegisterAtFirstLaunch(state) { setLoginItem(true) }
            if state == .enabled || state == .requiresApproval { preferences.recordLoginSetup() }
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        scheduleDisplayUpdates()
    }

    private func observeWake() {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake(_:)),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func didWake(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.refreshAfterWake() }
    }

    private func refreshAfterWake() {
        wakeRetry?.cancel()
        quotaLog.info("System wake: refreshing enabled providers")
        refresh()
        // App Server and Grok CLI have bounded reads. Give the first poll time to finish
        // and the network time to reconnect before retrying only missing/stale readings.
        let retry = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let now = self.clock()
            for provider in Provider.allCases where self.isOn(provider) {
                let reading = self.successes[provider]
                let weekly = reading?.windows?.first(where: \.isWeekly)
                if reading == nil || weekly?.reset(measuredAt: reading?.measuredAt) == nil
                    || reading.map({ self.readingIsStale(provider, reading: $0, now: now) }) == true
                    || (weekly?.reset(measuredAt: reading?.measuredAt) ?? .infinity) <= now {
                    self.refresh(provider)
                }
            }
        }
        wakeRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + wakeRetryDelay, execute: retry)
    }

    private func scheduleDisplayUpdates() {
        displayTimer?.invalidate()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.update() }
        RunLoop.main.add(timer, forMode: .common)
        displayTimer = timer
    }

    func menuWillOpen(_ menu: NSMenu) {
        let previouslyAvailable = availableProviders
        availableProviders = Set(Provider.allCases.filter(checkCLI))
        for provider in Provider.allCases where !previouslyAvailable.contains(provider) && isOn(provider) {
            refresh(provider)
        }
        update()
        trackingMenu = true
    }

    func menuDidClose(_ menu: NSMenu) {
        trackingMenu = false
        update()
    }

    private func refresh() {
        availableProviders = Set(Provider.allCases.filter(checkCLI))
        update()
        for provider in Provider.allCases where isOn(provider) { refresh(provider) }
    }

    private func refresh(_ provider: Provider) {
        guard pending.insert(provider).inserted else { return }
        update()
        let revision = routeRevision[provider, default: 0]
        DispatchQueue.global(qos: .utility).async { [readQuota] in
            let reading = readQuota(provider)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending.remove(provider)
                guard self.routeRevision[provider, default: 0] == revision else {
                    if self.isOn(provider) { self.refresh(provider) }
                    return
                }
                if reading.errorCode == "cli_missing", !self.checkCLI(provider) {
                    self.availableProviders.remove(provider)
                }
                if self.isOn(provider) {
                    if let error = reading.errorCode {
                        self.quotaLog.warning("Poll failed: \(provider.rawValue, privacy: .public) \(error, privacy: .public)")
                        self.errors[provider] = error
                        if provider == .codex,
                           error == "account_changed" ||
                           (reading.accountKey != nil && reading.accountKey != self.successes[provider]?.accountKey) {
                            self.successes[provider] = nil
                        }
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
        guard let id = sender.representedObject as? String, let provider = Provider(rawValue: id),
              isAvailable(provider) else { return }
        let enable = !isOn(provider)
        preferences.storage.set(enable, forKey: provider.key)
        successes[provider] = nil
        errors[provider] = nil
        if enable { refresh(provider) }
        update()
    }

    @objc private func chooseNetworkRoute(_ sender: NSMenuItem) {
        guard let values = sender.representedObject as? [String], values.count == 2,
              let provider = Provider(rawValue: values[0]) else { return }
        var route = values[1]
        if route == "custom" {
            let alert = NSAlert()
            alert.messageText = t("\(provider.name) quota proxy", "Прокси квот \(provider.name)")
            alert.informativeText = t("HTTP or HTTPS proxy URL, without credentials.", "Адрес HTTP- или HTTPS-прокси без логина и пароля.")
            let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
            let current = preferences.networkRoute(for: provider.rawValue)
            input.stringValue = ["system", "direct"].contains(current) ? "" : current
            input.placeholderString = "http://127.0.0.1:8080"
            alert.accessoryView = input
            alert.addButton(withTitle: t("Save", "Сохранить"))
            alert.addButton(withTitle: t("Cancel", "Отмена"))
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            route = input.stringValue
        }
        guard preferences.chooseNetworkRoute(route, for: provider.rawValue) else {
            let alert = NSAlert()
            alert.messageText = t("Invalid proxy URL", "Некорректный адрес прокси")
            alert.informativeText = t("Enter an HTTP or HTTPS proxy URL without credentials, query, or fragment.",
                                      "Введите HTTP- или HTTPS-адрес прокси без логина, пароля и параметров запроса.")
            alert.runModal()
            return
        }
        routeRevision[provider, default: 0] += 1
        if isOn(provider) { refresh(provider) }
        update()
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: appName])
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


    private func workSample(_ window: Reading.Window, _ reading: Reading) -> WorkSample? {
        guard let at = reading.measuredAt, let reset = window.reset(measuredAt: at), let duration = window.duration,
              Pace.usesDailyBudget(duration) else { return nil }
        return WorkSample(used: window.used, at: at, reset: reset, duration: duration)
    }

    private func historyKey(_ provider: Provider, reading: Reading?) -> String? {
        switch provider {
        case .codex: return reading?.accountKey.map { "codex.\($0)" }
        case .grok: return provider.rawValue
        }
    }

    private func observeWork(_ provider: Provider, reading: Reading) {
        guard let key = historyKey(provider, reading: reading) else { return }
        for window in reading.windows ?? [] {
            guard let sample = workSample(window, reading) else { continue }
            workLedger.observe("\(key).\(window.kind)", sample: sample, schedule: preferences.workSchedule)
        }
        preferences.storeWorkLedger(workLedger)
        if let weekly = reading.windows?.first(where: \.isWeekly), let sample = workSample(weekly, reading) {
            weeklyUsage[key, default: WeeklyUsage(reset: sample.reset)].observe(sample)
            storeWeeklyUsage()
        }
    }

    private func storeWeeklyUsage() {
        if let data = try? JSONEncoder().encode(weeklyUsage) {
            preferences.storage.set(data, forKey: "weeklyUsageHistory")
        }
    }

    private func resetPlan(_ provider: Provider, window: Reading.Window, reading: Reading,
                           now: TimeInterval) -> ResetQuotaPlan? {
        guard window.isWeekly, let reset = window.reset(measuredAt: reading.measuredAt) else { return nil }
        return preferences[manualResetWeek: provider.rawValue]?.plan(for: resetPlanIdentity(provider, reading: reading),
                                                                     reset: reset, now: now)
    }

    private func resetPlanIdentity(_ provider: Provider, reading: Reading) -> String? {
        provider == .codex ? reading.accountKey : provider.rawValue
    }

    private func resetWeekCandidate(_ provider: Provider, now: TimeInterval) -> ManualResetWeek? {
        guard isOn(provider), let reading = successes[provider], !readingIsStale(provider, reading: reading, now: now),
              let account = resetPlanIdentity(provider, reading: reading), let weekly = reading.windows?.first(where: \.isWeekly),
              let reset = weekly.reset(measuredAt: reading.measuredAt), reset > now else { return nil }
        return ManualResetWeek(accountKey: account, startedAt: now, initialReset: reset, initialUsed: weekly.used)
    }

    @objc private func toggleManualResetWeek(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let provider = Provider(rawValue: id) else { return }
        let now = clock()
        if let week = preferences[manualResetWeek: id], now < week.endsAt {
            preferences[manualResetWeek: id] = nil
        } else {
            preferences[manualResetWeek: id] = resetWeekCandidate(provider, now: now)
        }
        update()
    }

    private func workProgress(_ provider: Provider, window: Reading.Window, reading: Reading, now: TimeInterval) -> WorkProgress? {
        guard let key = historyKey(provider, reading: reading), let sample = workSample(window, reading),
              let progress = workLedger.progress("\(key).\(window.kind)", sample: sample, now: now,
                                                schedule: preferences.workSchedule, weekendFraction: weekendFraction) else { return nil }
        guard let plan = resetPlan(provider, window: window, reading: reading, now: now) else { return progress }
        guard now < plan.deadline else { return nil }
        let dayStart = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: now)).timeIntervalSince1970
        let baseline = dayStart <= plan.start ? max(plan.startingUsed, sample.used - progress.dayUsed) : sample.used - progress.dayUsed
        let start = max(dayStart, plan.start)
        guard let limit = preferences.workSchedule.budgetToday(used: baseline, reset: plan.deadline,
                                                               duration: sample.duration, from: start,
                                                               weekendFraction: weekendFraction) else { return nil }
        return WorkProgress(baselineAt: max(plan.start, progress.baselineAt), dayUsed: max(0, sample.used - baseline),
                            dayLimit: limit, windowRemaining: progress.windowRemaining)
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
        var dailyExceeded = false
    }

    private func badge(_ provider: Provider, quota: BadgeQuota, now: TimeInterval) -> Badge {
        let mark = quota == .daily ? t("D", "Д") : t("W", "Н")
        guard let reading = successes[provider], let windows = reading.windows, !windows.isEmpty else {
            return Badge(name: provider.name, number: pending.contains(provider) ? "…" : "—", pace: .unknown, mark: mark, quota: quota)
        }
        let isStale = stale(provider, now: now)
        let choices = windows.map {
            let plan = resetPlan(provider, window: $0, reading: reading, now: now)
            let pace: Pace
            if isStale {
                pace = .unknown
            } else if let plan {
                let used = plan.startingUsed == 100 ? 100 : max(0, ($0.used - plan.startingUsed) / (100 - plan.startingUsed) * 100)
                pace = Pace.estimate(used: used, reset: $0.reset(measuredAt: reading.measuredAt), duration: $0.duration,
                                     now: now, weekendFraction: weekendFraction,
                                     planningStart: plan.start, planningDeadline: plan.deadline)
            } else {
                pace = $0.pace(measuredAt: reading.measuredAt, now: now, weekendFraction: weekendFraction)
            }
            return (window: $0, pace: pace)
        }
        let chosen = choices.max { a, b in
            a.pace == b.pace ? a.window.used < b.window.used : a.pace.rawValue < b.pace.rawValue
        }!
        // Don't promise enough quota if any active window has no usable reset time.
        let pace = chosen.pace == .safe && choices.contains(where: { $0.pace == .unknown }) ? .unknown : chosen.pace
        var dailyExceeded = false
        var number = "—"
        if let weekly = windows.first(where: \.isWeekly) {
            let weeklyStale = readingIsStale(provider, reading: reading, now: now)
                || (weekly.reset(measuredAt: reading.measuredAt) ?? .infinity) <= now
            if !weeklyStale {
                dailyExceeded = workProgress(provider, window: weekly, reading: reading, now: now)?.exceeded == true
            }
            if quota == .weekly {
                number = "\(weeklyStale ? "~" : "")\(Int(weekly.used.rounded()))%"
            } else {
                let referenceTime = weeklyStale ? reading.measuredAt : now
                if let referenceTime, let remaining = dailyAllowance(provider, window: weekly, reading: reading, now: referenceTime)?.normalized {
                    number = (weeklyStale ? "~" : "") + dailyPercent(remaining)
                }
            }
        }
        return Badge(name: provider.name, number: number, pace: pace, mark: mark, quota: quota, dailyExceeded: dailyExceeded)
    }

    private func dailyPercent(_ remaining: Double) -> String {
        let rounded = remaining.rounded()
        return remaining < 0 && rounded == 0 ? "−<1%"
            : "\(rounded.formatted(.number.locale(language.locale).grouping(.never).precision(.fractionLength(0))))%"
    }

    private func dailyAllowance(_ provider: Provider, window: Reading.Window, reading: Reading,
                                now: TimeInterval) -> (spendable: Double, normalized: Double?, plan: Double)? {
        guard historyKey(provider, reading: reading) != nil else { return nil }
        if let progress = workProgress(provider, window: window, reading: reading, now: now) {
            return (progress.dayRemaining, progress.dayRemainingPercent, progress.dayLimit)
        }
        // Between midnight and the first new reading, show the unspent plan from the previous day's fresh sample.
        let schedule = preferences.workSchedule
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: Date(timeIntervalSince1970: now)).timeIntervalSince1970
        guard let sample = workSample(window, reading), sample.at < midnight else { return nil }
        let target = resetPlan(provider, window: window, reading: reading, now: now)
        let deadline = target?.deadline ?? sample.reset
        guard now < deadline else { return nil }
        let dayStart = max(midnight, target?.start ?? sample.reset - sample.duration)
        guard let plan = schedule.budgetToday(used: sample.used, reset: deadline, duration: sample.duration,
                                              from: dayStart, weekendFraction: weekendFraction, calendar: calendar) else { return nil }
        return (plan, plan > 0 ? 100 : nil, plan)
    }

    private func badgeIcon(_ selected: [Badge]) -> NSImage {
        let badges = selected.isEmpty ? [Badge(name: "AI", number: "—", pace: .unknown)] : selected
        let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        let numberAttributes: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: NSColor.white]
        let numbers = badges.map { NSAttributedString(string: $0.number, attributes: numberAttributes) }
        let markFont = NSFont.systemFont(ofSize: 8, weight: .heavy)
        let marks = badges.map { badge in badge.mark.map { NSAttributedString(string: $0, attributes: [
            .font: markFont, .foregroundColor: NSColor.white,
        ]) } }
        let markWidths = marks.map { $0.map { max(9, ceil($0.size().width) + 2) } ?? 0 }
        let overlap: CGFloat = 3
        let widths = zip(numbers, markWidths).map { number, markWidth in
            max(28, ceil(number.size().width) + 7 + max(0, markWidth - overlap))
        }
        func textY(_ font: NSFont, centeredAt center: CGFloat) -> CGFloat {
            (center - font.capHeight / 2 + font.descender).rounded()
        }
        let width = widths.reduce(0, +) + CGFloat((badges.count - 1) * 3)
        let image = NSImage(size: NSSize(width: width, height: 20), flipped: false) { _ in
            var x: CGFloat = 0
            for (index, badge) in badges.enumerated() {
                let badgeWidth = widths[index]
                let markWidth = markWidths[index]
                let outline = NSBezierPath(roundedRect: NSRect(x: x + 0.5, y: 0.5, width: badgeWidth - 1, height: 19),
                                           xRadius: 4, yRadius: 4)
                let fill: NSColor
                switch (badge.quota, badge.pace) {
                case (.daily, .safe): fill = NSColor(srgbRed: 0.00, green: 0.47, blue: 0.44, alpha: 1)
                case (.daily, .close): fill = NSColor(srgbRed: 0.49, green: 0.38, blue: 0.00, alpha: 1)
                case (.daily, .risk): fill = NSColor(srgbRed: 0.57, green: 0.13, blue: 0.38, alpha: 1)
                case (.weekly, .safe): fill = NSColor(srgbRed: 0.25, green: 0.45, blue: 0.02, alpha: 1)
                case (.weekly, .close): fill = NSColor(srgbRed: 0.64, green: 0.25, blue: 0.04, alpha: 1)
                case (.weekly, .risk): fill = NSColor(srgbRed: 0.66, green: 0.15, blue: 0.13, alpha: 1)
                case (_, .unknown): fill = NSColor(srgbRed: 0.32, green: 0.34, blue: 0.37, alpha: 1)
                }
                fill.setFill()
                outline.fill()
                let number = numbers[index]
                let contentWidth = number.size().width + max(0, markWidth - overlap)
                let numberX = x + ((badgeWidth - contentWidth) / 2).rounded(.down)
                number.draw(at: NSPoint(x: numberX, y: textY(numberFont, centeredAt: 9)))
                if let mark = marks[index] {
                    // Cover only the upper-right edge of %, leaving its diagonal and lower dot readable.
                    let markX = numberX + ceil(number.size().width) - overlap
                    let markFill = badge.quota == .daily
                        ? NSColor(srgbRed: 0.07, green: 0.23, blue: 0.52, alpha: 1)
                        : NSColor(srgbRed: 0.41, green: 0.23, blue: 0.03, alpha: 1)
                    NSGraphicsContext.saveGraphicsState()
                    outline.addClip()
                    markFill.setFill()
                    NSBezierPath(roundedRect: NSRect(x: markX, y: 11, width: markWidth, height: 8),
                                 xRadius: 2, yRadius: 2).fill()
                    mark.draw(at: NSPoint(x: markX + (markWidth - mark.size().width) / 2,
                                          y: textY(markFont, centeredAt: 15)))
                    NSGraphicsContext.restoreGraphicsState()
                }
                if badge.dailyExceeded {
                    NSColor(srgbRed: 1, green: 0.33, blue: 0.35, alpha: 1).setStroke()
                    outline.lineWidth = 2
                    outline.stroke()
                }

                x += badgeWidth + 3
            }
            return true
        }
        return image
    }

    private func stale(_ provider: Provider, now: TimeInterval) -> Bool {
        guard let reading = successes[provider] else { return false }
        return readingIsStale(provider, reading: reading, now: now)
            || reading.windows?.contains(where: { ($0.reset(measuredAt: reading.measuredAt) ?? .infinity) <= now }) == true
    }

    private func readingIsStale(_ provider: Provider, reading: Reading, now: TimeInterval) -> Bool {
        errors[provider] != nil || (reading.measuredAt.map { now - $0 > 20 * 60 } ?? true)
    }

    private func update() {
        let selected = Provider.allCases.filter(isOn)
        let now = clock()
        for provider in Provider.allCases {
            if let week = preferences[manualResetWeek: provider.rawValue], now >= week.endsAt {
                preferences[manualResetWeek: provider.rawValue] = nil
            }
        }
        let quota = preferences.badgeQuota(elapsed: now - displayEpoch)
        let metric = quota == .daily ? t("Daily budget left", "Остаток дневной нормы") : t("Weekly quota used", "Расход недельного лимита")
        let badges = selected.map { badge($0, quota: quota, now: now) }
        let summary = badges.map {
            let base = "\($0.name) — \(metric): \($0.number), \(language.forecast($0.pace))"
            return $0.dailyExceeded ? "\(base), \(t("Daily budget exceeded", "Дневная норма превышена"))" : base
        }.joined(separator: " · ")
        status.button?.image = badgeIcon(badges)
        status.button?.imagePosition = .imageOnly
        status.button?.setAccessibilityLabel(summary.isEmpty ? appName : summary)
        status.button?.toolTip = summary.isEmpty ? t("\(appName) — choose subscriptions", "\(appName) — выберите подписки") : summary
        guard !trackingMenu else { return }
        menu.removeAllItems()
        if !isAvailable(.codex) {
            info(t("Install the Codex CLI to see Codex usage", "Установите Codex CLI, чтобы видеть расход лимита Codex"), in: menu)
        }
        if selected.isEmpty && !availableProviders.isEmpty {
            info(t("Choose subscriptions in Settings", "Выберите подписки в настройках"), in: menu)
        }
        for provider in selected {
            addCard(overview(provider, now: now), to: menu)
        }
        menu.addItem(.separator())
        action(t("Refresh", "Обновить"), selector: #selector(refreshAction), shortcut: "r").isEnabled = !selected.isEmpty
        addSubmenu(t("Settings", "Настройки"), settingsMenu(), to: menu)
        menu.addItem(.separator())
        _ = action(t("About \(appName)", "О приложении \(appName)"), selector: #selector(showAbout))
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

    private func overview(_ provider: Provider, now: TimeInterval) -> MenuUsageCard {
        let card = MenuUsageCard()
        card.addText(provider.name, prominent: true)
        var weeklyLeft = "—", reset = "—", spendable = "—", dailyLeft = "—", resets = "—"
        var planNote = ""
        if let reading = successes[provider] {
            let isStale = stale(provider, now: now)
            if isStale {
                if let measuredAt = reading.measuredAt {
                    let date = formatDate(measuredAt)
                    card.addText(t("Stale data · Last successful reading: \(date)",
                                   "Данные устарели · Последний успешный замер: \(date)"), subdued: true)
                } else {
                    card.addText(t("Stale data", "Данные устарели"), subdued: true)
                }
            }
            let referenceTime = isStale ? reading.measuredAt ?? now : now
            if let weekly = reading.windows?.first(where: \.isWeekly) {
                let date = weekly.reset(measuredAt: reading.measuredAt)
                if let plan = resetPlan(provider, window: weekly, reading: reading, now: now) {
                    let date = formatDate(plan.deadline)
                    let label: String
                    if !plan.expectsManualReset {
                        label = t("Quota plan through: \(date)", "План расхода до: \(date)")
                    } else if now >= plan.deadline {
                        label = t("Reset target passed: \(date)", "Цель сброса прошла: \(date)")
                    } else {
                        label = t("Manual reset target: \(date)", "Цель ручного сброса: \(date)")
                    }
                    card.addText(label, subdued: true)
                }
                if date.map({ $0 > referenceTime }) ?? true {
                    weeklyLeft = allowancePercent(100 - weekly.used)
                    if let date { reset = formatDate(date) }
                    if let daily = dailyAllowance(provider, window: weekly, reading: reading, now: referenceTime) {
                        spendable = allowancePercent(daily.spendable)
                        if let normalized = daily.normalized { dailyLeft = dailyPercent(normalized) }
                        let plan = allowancePercent(daily.plan)
                        let weekend = WorkSchedule.isWeekend(Date(timeIntervalSince1970: referenceTime), calendar: .current)
                        if weekend {
                            let rate = preferences.weekendPercent
                            planNote = t(" · Weekend plan: \(plan) (\(rate)% of weekday rate)",
                                         " · План на выходной: \(plan) (\(rate)% от нормы будня)")
                        } else {
                            planNote = t(" · Weekday plan: \(plan)", " · План на будний день: \(plan)")
                        }
                    }
                }
            }
            if let credits = reading.resetCredits {
                resets = String(max(0, credits.availableCount - credits.deadlines.filter { $0 <= referenceTime }.count))
            }
        } else if let error = errors[provider] {
            card.addText(language.failure(error, provider: provider.name), subdued: true)
        }
        card.addText(t("Weekly quota left: \(weeklyLeft) · Resets: \(reset)", "Недельный лимит: осталось \(weeklyLeft) · Сброс: \(reset)"))
        card.addText(t("Can still spend today: \(spendable) of weekly quota", "Сегодня можно потратить ещё: \(spendable) недельного лимита") + planNote)
        card.addText(t("Daily budget left: \(dailyLeft)", "Остаток дневной нормы: \(dailyLeft)"))
        card.addText(t("Manual resets banked: \(resets)", "Ручных сбросов в запасе: \(resets)"))
        if let reading = successes[provider], let key = historyKey(provider, reading: reading),
           let weekly = reading.windows?.first(where: \.isWeekly),
           let reset = weekly.reset(measuredAt: reading.measuredAt),
           let usage = weeklyUsage[key], abs(usage.reset - reset) <= 60, !usage.points.isEmpty {
            let schedule = preferences.workSchedule
            let plan: [QuotaPoint]
            if let target = resetPlan(provider, window: weekly, reading: reading, now: now) {
                plan = schedule.quotaPlan(from: target.start, to: target.deadline, startingUsed: target.startingUsed,
                                          weekendFraction: weekendFraction)
            } else {
                plan = schedule.weeklyPlan(endingAt: usage.reset, weekendFraction: weekendFraction)
            }
            card.addChart(plan: plan, usage: usage, language: language)
        }
        return card
    }

    private func settingsMenu() -> NSMenu {
        let settings = NSMenu()
        settings.autoenablesItems = false
        if !availableProviders.isEmpty { info(t("Subscriptions", "Подписки"), in: settings) }
        for provider in Provider.allCases where isAvailable(provider) {
            let item = action(provider.name, selector: #selector(toggle(_:)), in: settings)
            item.representedObject = provider.rawValue
            item.state = isOn(provider) ? .on : .off
        }
        for provider in Provider.allCases where isAvailable(provider) {
            let item = action(t("\(provider.name) manual-reset plan (one week)", "План ручного сброса \(provider.name) (на неделю)"),
                              selector: #selector(toggleManualResetWeek(_:)), in: settings)
            item.representedObject = provider.rawValue
            if let week = preferences[manualResetWeek: provider.rawValue] {
                item.state = .on
                let date = formatDate(week.endsAt)
                info(t("\(provider.name) plan ends: \(date)", "План \(provider.name) действует до: \(date)"), in: settings)
            } else {
                item.isEnabled = resetWeekCandidate(provider, now: clock()) != nil
            }
        }
        if !availableProviders.isEmpty { settings.addItem(.separator()) }
        let routesMenu = NSMenu()
        for provider in Provider.allCases {
            let choices = NSMenu()
            let current = preferences.networkRoute(for: provider.rawValue)
            for (value, title) in [("system", t("System route", "Системный маршрут")),
                                   ("direct", t("Direct", "Напрямую")),
                                   ("custom", t("Custom proxy…", "Свой прокси…"))] {
                let item = action(title, selector: #selector(chooseNetworkRoute(_:)), in: choices)
                item.representedObject = [provider.rawValue, value]
                item.state = (current == value || (value == "custom" && !["system", "direct"].contains(current))) ? .on : .off
            }
            if !["system", "direct"].contains(current) { info(current, in: choices) }
            addSubmenu(provider.name, choices, to: routesMenu)
        }
        addSubmenu(t("Quota connection", "Подключение для квот"), routesMenu, to: settings)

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
        displayMenu.addItem(optionPicker(t("Switch every \(minutes) min", "Переключать каждые \(minutes) мин"),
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

    private func optionPicker(_ name: String, options: [Int], current: Int, selector: Selector,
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


    private func allowancePercent(_ value: Double) -> String {
        value > 0 && value < 0.1 ? "<\(percent(0.1))" : percent(value)
    }

    private func formatDate(_ timestamp: TimeInterval) -> String {
        Date(timeIntervalSince1970: timestamp).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: language.locale))
    }
}

#if MENU_SMOKE
@MainActor func wakeSmokeFixture(storage: UserDefaults) -> (NSMenu, NSStatusBarButton, AnyObject) {
    MenuBar.wakeSmokeFixture(storage: storage)
}

@MainActor func menuSmokeFixture(storage: UserDefaults, grokInstalled: Bool = false, codexInstalled: Bool = true) -> (NSMenu, AnyObject) {
    MenuBar.smokeFixture(storage: storage, grokInstalled: grokInstalled, codexInstalled: codexInstalled)
}

@MainActor func badgeSmokeFixture(storage: UserDefaults, openingDay: Int = 23) -> (NSMenu, NSStatusBarButton, (TimeInterval, Double?) -> Void) {
    let (menu, button, show) = MenuBar.badgeSmokeFixture(storage: storage, openingDay: openingDay)
    return (menu, button, { elapsed, used in show(elapsed, used, "smoke") })
}

@MainActor func accountSmokeFixture(storage: UserDefaults) -> (NSMenu, NSStatusBarButton, (TimeInterval, Double?, String?) -> Void) {
    MenuBar.badgeSmokeFixture(storage: storage, openingDay: 23)
}

@MainActor func grokResetSmokeFixture(storage: UserDefaults) -> (NSMenu, NSStatusBarButton, (TimeInterval, Double?, String?) -> Void) {
    MenuBar.badgeSmokeFixture(storage: storage, openingDay: 23, provider: .grok)
}

extension MenuBar {
    fileprivate static func wakeSmokeFixture(storage: UserDefaults) -> (NSMenu, NSStatusBarButton, AnyObject) {
        let calendar = Calendar.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 10))!.timeIntervalSince1970
        let reset = now + 4 * 86_400
        let fresh = Reading(windows: [.init(kind: "primary", used: 20, resetEpoch: reset, resetText: nil, durationMins: 10080)],
                            measuredAt: now, errorCode: nil, resetCredits: nil, accountKey: "smoke")
        var attempts = 0
        let preferences = MenuPreferences(storage: storage)
        let delegate = MenuBar(preferences: preferences, clock: { now }, readQuota: { _ in
            attempts += 1
            return attempts == 1 ? Reading(windows: nil, measuredAt: nil, errorCode: "no_data", resetCredits: nil, accountKey: nil) : fresh
        }, wakeRetryDelay: 0.2, checkCLI: { $0 == .codex })
        delegate.language = .en
        preferences.chooseBadgeMode(.daily)
        storage.removeObject(forKey: "workUsageCheckpoint")
        storage.set(true, forKey: Provider.codex.key)
        delegate.successes[.codex] = fresh
        delegate.observeWork(.codex, reading: fresh)
        delegate.observeWake()
        delegate.update()
        return (delegate.menu, delegate.status.button!, delegate)
    }

    fileprivate static func smokeFixture(storage: UserDefaults, grokInstalled: Bool, codexInstalled: Bool) -> (NSMenu, AnyObject) {
        let delegate = MenuBar(preferences: MenuPreferences(storage: storage))
        if grokInstalled { delegate.availableProviders.insert(.grok) }
        if !codexInstalled { delegate.availableProviders.remove(.codex) }
        delegate.language = .en
        storage.set(true, forKey: Provider.codex.key)
        let now = Date().timeIntervalSince1970
        delegate.successes[.codex] = Reading(windows: [.init(kind: "primary", used: 65, resetEpoch: now + 3600,
                                                          resetText: nil, durationMins: 300)],
                                             measuredAt: now, errorCode: nil,
                                             resetCredits: .init(availableCount: 1, deadlines: [now + 7200], noExpiryCount: 0), accountKey: "smoke")
        delegate.update()
        return (delegate.menu, delegate)
    }

    fileprivate static func badgeSmokeFixture(storage: UserDefaults, openingDay: Int, provider: Provider = .codex) -> (NSMenu, NSStatusBarButton, (TimeInterval, Double?, String?) -> Void) {
        let calendar = Calendar.current
        let opening = calendar.date(from: DateComponents(year: 2026, month: 11, day: openingDay, hour: 9))!
        let reset = calendar.date(byAdding: .day, value: 5, to: calendar.startOfDay(for: opening))!.timeIntervalSince1970
        var now = opening.timeIntervalSince1970
        let delegate = MenuBar(preferences: MenuPreferences(storage: storage), clock: { now })
        delegate.language = .en
        delegate.availableProviders.insert(provider)
        storage.set(true, forKey: provider.key)
        return (delegate.menu, delegate.status.button!, { elapsed, used, accountKey in
            now = opening.timeIntervalSince1970 + elapsed
            if let used {
                let reading = Reading(windows: [
                    .init(kind: "primary", used: 65, resetEpoch: now + 3600, resetText: nil, durationMins: 300),
                    .init(kind: "secondary", used: used, resetEpoch: reset, resetText: nil, durationMins: 10080),
                ], measuredAt: now, errorCode: nil, resetCredits: nil, accountKey: accountKey)
                delegate.successes[provider] = reading
                delegate.observeWork(provider, reading: reading)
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
