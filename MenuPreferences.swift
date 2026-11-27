import Foundation
import ServiceManagement

struct MenuPreferences {
    var storage: UserDefaults = .standard

    func language(preferred: [String] = Locale.preferredLanguages) -> InterfaceLanguage {
        if let value = storage.string(forKey: "interfaceLanguage"), let language = InterfaceLanguage(rawValue: value) {
            return language
        }
        return preferred.lazy.compactMap { InterfaceLanguage(rawValue: String($0.prefix(2)).lowercased()) }.first ?? .en
    }

    func choose(_ language: InterfaceLanguage) {
        storage.set(language.rawValue, forKey: "interfaceLanguage")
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

    var workSchedule: WorkSchedule {
        let start = storage.integer(forKey: "workStartHour")
        let hours = storage.integer(forKey: "workdayHours")
        return WorkSchedule(startHour: WorkSchedule.startOptions.contains(start) ? start : 9,
                            hours: WorkSchedule.durationOptions.contains(hours) ? hours : 10)
    }

    func chooseWorkStart(_ value: Int) {
        guard WorkSchedule.startOptions.contains(value) else { return }
        storage.set(value, forKey: "workStartHour")
    }

    func chooseWorkHours(_ value: Int) {
        guard WorkSchedule.durationOptions.contains(value) else { return }
        storage.set(value, forKey: "workdayHours")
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
