import AppKit

@main
struct MenuSmoke {
    @MainActor static func main() {
        _ = NSApplication.shared
        let domain = "app.aiusagebar.menu-smoke.\(UUID().uuidString)"
        let storage = UserDefaults(suiteName: domain)!
        defer { storage.removePersistentDomain(forName: domain) }
        let (menu, delegate) = menuSmokeFixture(storage: storage)
        defer { withExtendedLifetime(delegate) {} }
        let root = menu.items.filter { !$0.isSeparatorItem }
        precondition(root.count == 5)
        let details = root[1].submenu!
        let settings = root[3].submenu!
        func labels(_ view: NSView) -> [String] {
            (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap(labels)
        }
        let overview = labels(root[0].view!)
        let full = labels(details.items[0].view!)
        precondition(overview.contains("65%") && overview.contains("Available until reset: 35%"))
        precondition(!overview.contains(where: { $0.hasPrefix("Resets:") || $0.contains("banked") }))
        precondition(full.contains(where: { $0.hasPrefix("Resets:") }))
        precondition(full.contains("Manual resets banked: 1"))
        precondition(settings.items.contains(where: { $0.title == "Launch at Login" }))
        precondition(settings.items.contains(where: { $0.title == "Subscriptions" }))
        let russian = settings.item(withTitle: "Language")!.submenu!.item(withTitle: "Русский")!
        precondition(NSApp.sendAction(russian.action!, to: russian.target, from: russian))
        precondition(menu.item(withTitle: "Настройки") != nil)
        let provider = menu.item(withTitle: "Настройки")!.submenu!.item(withTitle: "Codex")!
        precondition(NSApp.sendAction(provider.action!, to: provider.target, from: provider))
        precondition(!storage.bool(forKey: "provider.codex"))
        precondition(menu.item(withTitle: "Codex — подробнее") == nil)
        print("Menu smoke passed")
    }
}
