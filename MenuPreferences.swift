import Foundation
import ServiceManagement

enum BadgeQuota: String {
    case daily, weekly
}

enum BadgeMode: String, CaseIterable {
    case weekly, daily, alternating
}

struct MenuPreferences {
    var storage: UserDefaults = .standard

    func networkRoute(for provider: String) -> String {
        storage.string(forKey: "networkRoute.\(provider)") ?? "system"
    }

    @discardableResult
    func chooseNetworkRoute(_ value: String, for provider: String) -> Bool {
        let route = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if route == "system" {
            storage.removeObject(forKey: "networkRoute.\(provider)")
        } else if route == "direct" {
            storage.set(route, forKey: "networkRoute.\(provider)")
        } else {
            guard let url = URLComponents(string: route),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
                  url.path.isEmpty || url.path == "/", url.query == nil, url.fragment == nil,
                  url.port.map({ (1...65535).contains($0) }) ?? true else { return false }
            storage.set(route, forKey: "networkRoute.\(provider)")
        }
        return true
    }

    func quotaEnvironment(for provider: String, inherited: [String: String]) -> [String: String] {
        guard let route = storage.string(forKey: "networkRoute.\(provider)"), !route.isEmpty, route != "system" else { return inherited }
        var environment = inherited
        let proxyKeys = ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"]
        for key in proxyKeys {
            environment[key] = route == "direct" ? nil : route
        }
        environment["NO_PROXY"] = nil
        environment["no_proxy"] = nil
        return environment
    }

    func language(preferred: [String] = Locale.preferredLanguages) -> InterfaceLanguage {
        if let value = storage.string(forKey: "interfaceLanguage"), let language = InterfaceLanguage(rawValue: value) {
            return language
        }
        return preferred.lazy.compactMap { InterfaceLanguage(rawValue: String($0.prefix(2)).lowercased()) }.first ?? .en
    }

    func choose(_ language: InterfaceLanguage) {
        storage.set(language.rawValue, forKey: "interfaceLanguage")
    }

    static let badgeIntervalOptions = [1, 2, 5, 10, 15, 30, 60]

    var badgeMode: BadgeMode {
        storage.string(forKey: "badgeMode").flatMap(BadgeMode.init(rawValue:)) ?? .weekly
    }

    func chooseBadgeMode(_ mode: BadgeMode) {
        storage.set(mode.rawValue, forKey: "badgeMode")
    }

    var badgeInterval: Int {
        let value = storage.integer(forKey: "badgeIntervalMinutes")
        return Self.badgeIntervalOptions.contains(value) ? value : 5
    }

    func chooseBadgeInterval(_ minutes: Int) {
        guard Self.badgeIntervalOptions.contains(minutes) else { return }
        storage.set(minutes, forKey: "badgeIntervalMinutes")
    }

    func badgeQuota(elapsed: TimeInterval) -> BadgeQuota {
        switch badgeMode {
        case .weekly: return .weekly
        case .daily: return .daily
        case .alternating:
            let period = Double(badgeInterval * 60)
            return max(0, elapsed).truncatingRemainder(dividingBy: 2 * period) < period ? .daily : .weekly
        }
    }

    static let weekendOptions = [0, 30, 50, 100]

    var weekendPercent: Int {
        guard let value = storage.object(forKey: "weekendPercent") as? Int,
              Self.weekendOptions.contains(value) else { return 30 }
        return value
    }

    func chooseWeekendPercent(_ value: Int) {
        guard Self.weekendOptions.contains(value) else { return }
        storage.set(value, forKey: "weekendPercent")
    }

    // Keep honoring schedules saved before the controls were retired.
    var workSchedule: WorkSchedule {
        let start = storage.integer(forKey: "workStartHour")
        let hours = storage.integer(forKey: "workdayHours")
        return WorkSchedule(startHour: WorkSchedule.startOptions.contains(start) ? start : 9,
                            hours: WorkSchedule.durationOptions.contains(hours) ? hours : 13)
    }


    subscript(manualResetWeek provider: String) -> ManualResetWeek? {
        get {
            guard let data = storage.data(forKey: resetWeekKey(provider)) else { return nil }
            return try? JSONDecoder().decode(ManualResetWeek.self, from: data)
        }
        nonmutating set {
            storage.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: resetWeekKey(provider))
        }
    }

    private func resetWeekKey(_ provider: String) -> String {
        provider == "codex" ? "manualResetWeek" : "manualResetWeek.\(provider)"
    }

    func workLedger() -> WorkLedger {
        guard let data = storage.data(forKey: "workUsageCheckpoint") else { return WorkLedger() }
        return (try? JSONDecoder().decode(WorkLedger.self, from: data)) ?? WorkLedger()
    }

    func storeWorkLedger(_ ledger: WorkLedger) {
        if let data = try? JSONEncoder().encode(ledger) { storage.set(data, forKey: "workUsageCheckpoint") }
    }

    func shouldRegisterAtFirstLaunch(_ status: SMAppService.Status) -> Bool {
        // mainApp may report notFound until an installed bundle has its first BTM record.
        !storage.bool(forKey: "loginItemInitialized") && (status == .notRegistered || status == .notFound)
    }

    func recordLoginSetup() {
        storage.set(true, forKey: "loginItemInitialized")
    }
}

enum InterfaceLanguage: String, CaseIterable {
    case en, ru

    var name: String { self == .en ? "English" : "Русский" }
    var locale: Locale { Locale(identifier: self == .en ? "en_US" : "ru_RU") }
    func text(_ en: String, _ ru: String) -> String { self == .en ? en : ru }

    func window(kind: String, minutes: Double?) -> String {
        if kind == "weekly" { return text("Weekly", "Неделя") }
        if let minutes, let value = Int(exactly: minutes), value > 0 {
            if value.isMultiple(of: 1440) { return "\(value / 1440) \(text("d", "дн."))" }
            if value.isMultiple(of: 60) { return "\(value / 60) \(text("hr", "ч"))" }
            return "\(value) \(text("min", "мин"))"
        }
        return kind == "secondary" ? text("Secondary", "Дополнительный") : text("Primary", "Основной")
    }

    func failure(_ code: String, provider: String) -> String {
        switch code {
        case "cli_missing": return text("\(provider) CLI not found", "CLI \(provider) не найден")
        case "no_data": return text("No usage data. Check \(provider) login", "Нет данных. Проверьте вход: \(provider) login")
        default: return text("Could not read usage from \(provider) CLI", "Не удалось прочитать лимит через \(provider) CLI")
        }
    }

    func todayPlanLeft(_ value: String, weekly: Bool) -> String {
        let unit = quotaUnit(weekly: weekly)
        return text("Today’s plan: \(value) \(unit) left", "На сегодня: осталось \(value) \(unit)")
    }

    func todayPlanBudget(_ planned: String, weekly: Bool) -> String {
        let unit = quotaUnit(weekly: weekly)
        return text("Today’s budget: \(planned) \(unit)", "План на день: \(planned) \(unit)")
    }

    func todayPlanUsage(_ used: String, since: String) -> String {
        text("Used since first reading (\(since)): \(used)", "Потрачено с первого замера (\(since)): \(used)")
    }

    func badgeModeName(_ mode: BadgeMode) -> String {
        switch mode {
        case .weekly: return text("Weekly only", "Только недельный")
        case .daily: return text("Daily only", "Только дневной")
        case .alternating: return text("Alternate daily and weekly", "Чередовать дневной и недельный")
        }
    }

    private func quotaUnit(weekly: Bool) -> String {
        weekly ? text("of the weekly quota", "недельного лимита") : text("of this window’s quota", "лимита окна")
    }

    func forecast(_ pace: Pace) -> String {
        switch pace {
        case .unknown: return text("No forecast", "Нет прогноза")
        case .safe: return text("On track", "По текущему темпу хватит")
        case .close: return text("Little margin", "По текущему темпу впритык")
        case .risk: return text("May run out before reset", "По текущему темпу может не хватить")
        }
    }
}
