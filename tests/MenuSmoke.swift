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
        guard let display = settings.item(withTitle: "Menu bar display")?.submenu else {
            print("Menu bar display settings are missing")
            exit(1)
        }
        precondition(display.item(withTitle: "Weekly only")?.state == .on)
        precondition(display.item(withTitle: "Daily only") != nil)
        precondition(display.item(withTitle: "Alternate daily and weekly") != nil)
        let russian = settings.item(withTitle: "Language")!.submenu!.item(withTitle: "Русский")!
        precondition(NSApp.sendAction(russian.action!, to: russian.target, from: russian))
        precondition(menu.item(withTitle: "Настройки") != nil)
        let provider = menu.item(withTitle: "Настройки")!.submenu!.item(withTitle: "Codex")!
        precondition(NSApp.sendAction(provider.action!, to: provider.target, from: provider))
        precondition(!storage.bool(forKey: "provider.codex"))
        precondition(menu.item(withTitle: "Codex — подробнее") == nil)
        checkBadgeModes(storage: storage)
        checkBadgePalettes()
        print("Menu smoke passed")
    }

    @MainActor private static func checkBadgeModes(storage: UserDefaults) {
        let (menu, button, show) = badgeSmokeFixture(storage: storage)
        func display() -> NSMenu {
            menu.item(withTitle: "Settings")!.submenu!.item(withTitle: "Menu bar display")!.submenu!
        }
        func select(_ item: NSMenuItem) {
            precondition(NSApp.sendAction(item.action!, to: item.target, from: item))
        }
        func expect(_ text: String) {
            precondition(button.toolTip?.contains(text) == true, "Expected \(text), got \(button.toolTip ?? "nothing")")
        }
        show(-600, 20)
        expect("Weekly quota used: 20%") // Not the more heavily used five-hour window.
        select(display().item(withTitle: "Daily only")!)
        precondition(MenuPreferences(storage: storage).badgeMode == .daily)
        expect("Daily budget left: 100%") // Before the workday, a fresh reading can establish that today's plan is positive.
        show(0, nil)
        expect("Daily budget left: 100%") // No gap while waiting for the first in-hours reading.
        show(0, 20)
        expect("Daily budget left: 100%")
        show(15, 24)
        expect("Daily budget left: 75%")
        show(30, 36)
        expect("Daily budget left: 0%")
        show(45, 40)
        expect("Daily budget left: -25%")
        expect("Daily budget exceeded")
        select(display().item(withTitle: "Alternate daily and weekly")!)
        let interval = display().item(withTitle: "Switch every 5 min")!.submenu!
        select(interval.item(withTitle: "1 min")!)
        precondition(MenuPreferences(storage: storage).badgeInterval == 1)
        show(104, nil)
        expect("Daily budget left: -25%")
        show(105, nil)
        expect("Weekly quota used: 40%")
        show(165, nil)
        expect("Daily budget left: -25%")
        select(display().item(withTitle: "Weekly only")!)
        show(225, nil)
        expect("Weekly quota used: 40%")
        select(display().item(withTitle: "Daily only")!)
        show(1_300, nil)
        expect("Daily budget left: —")
        let midnight = 15.0 * 3600
        show(midnight - 60, 40)
        expect("Daily budget left: -25%")
        show(midnight + 60, nil)
        expect("Daily budget left: 100%")
        show(midnight + 120, 100)
        expect("Daily budget left: —") // Nothing to allocate when the weekly quota is exhausted.
    }

    @MainActor private static func checkBadgePalettes() {
        let domain = "app.aiusagebar.palette-smoke.\(UUID().uuidString)"
        let storage = UserDefaults(suiteName: domain)!
        defer { storage.removePersistentDomain(forName: domain) }
        let (menu, button, show) = badgeSmokeFixture(storage: storage)
        func select(_ mode: String) -> NSImage {
            let settings = menu.item(withTitle: "Settings")!.submenu!
            let item = settings.item(withTitle: "Menu bar display")!.submenu!.item(withTitle: mode)!
            precondition(NSApp.sendAction(item.action!, to: item.target, from: item))
            return button.image!
        }
        func background(_ image: NSImage) -> NSColor {
            let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
            let x = bitmap.pixelsWide * 2 / Int(image.size.width)
            return bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)!.usingColorSpace(.sRGB)!
        }
        var weekly = [NSImage]()
        var daily = [NSImage]()
        for (elapsed, used, forecast) in [(0.0, 5.0, "On track"), (15, 16, "Little margin"),
                                          (30, 25, "May run out before reset")] {
            show(elapsed, used)
            weekly.append(select("Weekly only"))
            precondition(button.toolTip?.contains(forecast) == true, button.toolTip ?? "No tooltip")
            daily.append(select("Daily only"))
            precondition(button.toolTip?.contains(forecast) == true, button.toolTip ?? "No tooltip")
        }
        show(1_300, nil)
        weekly.append(select("Weekly only"))
        daily.append(select("Daily only"))
        let weeklyColors = weekly.map(background)
        let dailyColors = daily.map(background)
        guard dailyColors[0].blueComponent - weeklyColors[0].blueComponent > 0.12 else {
            print("Safe daily and weekly badges need visibly different green palettes")
            exit(1)
        }
        for colors in [weeklyColors, dailyColors] {
            precondition(colors[0].greenComponent > max(colors[0].redComponent, colors[0].blueComponent))
            precondition(colors[1].redComponent > colors[1].greenComponent && colors[1].greenComponent > colors[1].blueComponent)
            precondition(colors[2].redComponent > max(colors[2].greenComponent, colors[2].blueComponent))
        }
        precondition(weeklyColors[1] != dailyColors[1] && weeklyColors[2] != dailyColors[2])
        precondition(weeklyColors[3] == dailyColors[3])
        if let path = ProcessInfo.processInfo.environment["AI_USAGE_BAR_SMOKE_PREVIEW"] {
            let preview = NSImage(size: NSSize(width: 352, height: 120), flipped: false) { rect in
                NSColor(srgbRed: 0.89, green: 0.89, blue: 0.9, alpha: 1).setFill()
                rect.fill()
                for (row, images) in [daily, weekly].enumerated() {
                    for (index, image) in images.enumerated() {
                        image.draw(in: NSRect(x: CGFloat(8 + index * 88), y: CGFloat(70 - row * 56),
                                              width: image.size.width * 2, height: image.size.height * 2))
                    }
                }
                return true
            }
            let bitmap = NSBitmapImageRep(data: preview.tiffRepresentation!)!
            try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        }
    }
}
