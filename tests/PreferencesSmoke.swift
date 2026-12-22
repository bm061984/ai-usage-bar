import Foundation

@main
struct PreferencesSmoke {
    static func main() {
        let domain = "app.aiusagebar.smoke.\(UUID().uuidString)"
        let storage = UserDefaults(suiteName: domain)!
        defer { storage.removePersistentDomain(forName: domain) }
        let preferences = MenuPreferences(storage: storage)
        let inherited = ["HTTPS_PROXY": "http://127.0.0.1:1188", "http_proxy": "http://127.0.0.1:1188",
                         "NO_PROXY": "chatgpt.com", "PATH": "/usr/bin"]
        precondition(preferences.quotaEnvironment(for: "codex", inherited: inherited) == inherited)
        storage.set("http://127.0.0.1:12087", forKey: "networkRoute.codex")
        storage.set("direct", forKey: "networkRoute.grok")
        let codex = preferences.quotaEnvironment(for: "codex", inherited: inherited)
        precondition(codex["HTTPS_PROXY"] == "http://127.0.0.1:12087")
        precondition(codex["http_proxy"] == codex["HTTPS_PROXY"] && codex["NO_PROXY"] == nil)
        precondition(preferences.quotaEnvironment(for: "grok", inherited: inherited) == ["PATH": "/usr/bin"])
        precondition(preferences.networkRoute(for: "codex") == "http://127.0.0.1:12087")
        precondition(preferences.chooseNetworkRoute("direct", for: "codex"))
        precondition(preferences.networkRoute(for: "grok") == "direct")
        precondition(!preferences.chooseNetworkRoute("http://user:secret@localhost:8080", for: "codex"))
        precondition(!preferences.chooseNetworkRoute("file:///tmp/proxy", for: "codex"))
        precondition(!preferences.chooseNetworkRoute("http://localhost:0", for: "codex"))
        precondition(preferences.networkRoute(for: "codex") == "direct")
        precondition(preferences.chooseNetworkRoute(" https://localhost:8443 ", for: "grok"))
        precondition(preferences.networkRoute(for: "grok") == "https://localhost:8443")
        precondition(MenuPreferences(storage: storage).networkRoute(for: "grok") == "https://localhost:8443")
        precondition(preferences.chooseNetworkRoute("system", for: "codex"))
        precondition(preferences.quotaEnvironment(for: "codex", inherited: inherited) == inherited)
        precondition(preferences.language(preferred: ["ru-RU"]) == .ru)
        precondition(preferences.language(preferred: ["de-DE"]) == .en)
        preferences.choose(.en)
        precondition(MenuPreferences(storage: storage).language(preferred: ["ru-RU"]) == .en)
        precondition(InterfaceLanguage.en.window(kind: "primary", minutes: 300) == "5 hr")
        precondition(InterfaceLanguage.ru.window(kind: "weekly", minutes: 10080) == "Неделя")
        precondition(InterfaceLanguage.en.window(kind: "secondary", minutes: nil) == "Secondary")
        precondition(InterfaceLanguage.ru.failure("cli_missing", provider: "codex") == "CLI codex не найден")
        precondition(InterfaceLanguage.en.forecast(.risk) == "May run out before reset")
        precondition(InterfaceLanguage.ru.todayPlanLeft("18,4%", weekly: true) == "На сегодня: осталось 18,4% недельного лимита")
        precondition(InterfaceLanguage.en.todayPlanLeft("18.4%", weekly: false) == "Today’s plan: 18.4% of this window’s quota left")
        precondition(InterfaceLanguage.en.todayPlanBudget("20.4%", weekly: true) == "Today’s budget: 20.4% of the weekly quota")
        precondition(InterfaceLanguage.en.todayPlanUsage("2%", since: "11:03 AM") == "Used since first reading (11:03 AM): 2%")
        precondition(InterfaceLanguage.ru.todayPlanUsage("2%", since: "11:03") == "Потрачено с первого замера (11:03): 2%")
        precondition(preferences.weekendPercent == 30)
        preferences.chooseWeekendPercent(50)
        precondition(MenuPreferences(storage: storage).weekendPercent == 50)
        precondition(preferences.workSchedule == WorkSchedule(startHour: 9, hours: 13))
        storage.set(10, forKey: "workStartHour")
        storage.set(12, forKey: "workdayHours")
        precondition(MenuPreferences(storage: storage).workSchedule == WorkSchedule(startHour: 10, hours: 12))

        precondition(preferences.shouldRegisterAtFirstLaunch(.notRegistered))
        precondition(!preferences.shouldRegisterAtFirstLaunch(.requiresApproval))
        precondition(!preferences.shouldRegisterAtFirstLaunch(.enabled))
        precondition(preferences.shouldRegisterAtFirstLaunch(.notFound))
        preferences.recordLoginSetup()
        precondition(!MenuPreferences(storage: storage).shouldRegisterAtFirstLaunch(.notRegistered))
        precondition(!MenuPreferences(storage: storage).shouldRegisterAtFirstLaunch(.notFound))
        print("Preferences smoke passed")
    }
}
