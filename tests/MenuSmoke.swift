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
        guard root.count == 4 else { print("Unexpected extra items in the quota menu"); exit(1) }
        let settings = root[2].submenu!
        precondition(labels(root[0].view!) == ["Codex", "Weekly quota left: — · Resets: —",
                                               "Can still spend today: — of weekly quota", "Daily budget left: —", "Manual resets banked: 1"])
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
        precondition(menu.items.allSatisfy { $0.view == nil })
        checkBadgeModes(storage: storage)
        checkWeekendPlan(storage: storage)
        checkBadgePalettes()
        print("Menu smoke passed")
    }

    private static func labels(_ view: NSView) -> [String] {
        (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap(labels)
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
        let beforeWork = labels(menu.items[0].view!)
        precondition(beforeWork.count == 5 && beforeWork[1].hasPrefix("Weekly quota left: 80% · Resets: "))
        precondition(beforeWork[2...].elementsEqual(["Can still spend today: 16% of weekly quota · Weekday plan: 16%", "Daily budget left: 100%", "Manual resets banked: —"]))
        if let path = ProcessInfo.processInfo.environment["AI_USAGE_BAR_CARD_PREVIEW"] {
            let card = menu.items[0].view!
            let bitmap = card.bitmapImageRepForCachingDisplay(in: card.bounds)!
            card.cacheDisplay(in: card.bounds, to: bitmap)
            let image = NSImage(size: card.bounds.size)
            image.addRepresentation(bitmap)
            let preview = NSImage(size: card.bounds.size, flipped: false) { rect in
                NSColor.windowBackgroundColor.setFill()
                rect.fill()
                image.draw(in: rect)
                return true
            }
            let png = NSBitmapImageRep(data: preview.tiffRepresentation!)!.representation(using: .png, properties: [:])!
            try! png.write(to: URL(fileURLWithPath: path))
        }
        select(display().item(withTitle: "Daily only")!)
        precondition(MenuPreferences(storage: storage).badgeMode == .daily)
        expect("Daily budget left: 100%") // First available sample of the calendar day.
        show(-300, 24)
        expect("Daily budget left: 75%") // Night spending is already counted before work.
        show(0, nil)
        expect("Daily budget left: 75%") // Starting work does not reset the balance.
        show(0, 24)
        expect("Daily budget left: 75%")

        show(15, 24)
        expect("Daily budget left: 75%")
        precondition(labels(menu.items[0].view!)[2...3].elementsEqual(["Can still spend today: 12% of weekly quota · Weekday plan: 16%", "Daily budget left: 75%"]))
        show(30, 36)
        expect("Daily budget left: 0%")
        show(45, 40)
        expect("Daily budget left: -25%")
        precondition(labels(menu.items[0].view!)[2...3].elementsEqual(["Can still spend today: 0% of weekly quota · Weekday plan: 16%", "Daily budget left: -25%"]))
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
        expect("Daily budget left: -300%") // Keep the day's baseline even when spending exhausts the weekly quota.
    }

    @MainActor private static func checkWeekendPlan(storage: UserDefaults) {
        let preferences = MenuPreferences(storage: storage)
        let (menu, _, show) = badgeSmokeFixture(storage: storage, openingDay: 28)
        defer { storage.removeObject(forKey: "weekendPercent") }
        for (rate, plan) in [(30, "7.5%"), (0, "0%"), (100, "18%")] {
            preferences.chooseWeekendPercent(rate)
            show(-600, 10)
            let values = labels(menu.items[0].view!)
            precondition(values.count == 5 && values[2] == "Can still spend today: \(plan) of weekly quota · Weekend plan: \(plan) (\(rate)% of weekday rate)")
        }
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
        func background(_ image: NSImage, caption: Bool = false) -> NSColor {
            let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
            let inset = bitmap.pixelsWide * 2 / Int(image.size.width)
            let x = caption ? inset : bitmap.pixelsWide - 1 - inset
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
        let weeklyColors = weekly.map { background($0) }
        let dailyColors = daily.map { background($0) }
        guard dailyColors[0].blueComponent - weeklyColors[0].blueComponent > 0.3 else {
            print("Safe daily and weekly badges need more distinct green palettes")
            exit(1)
        }
        for colors in [weeklyColors, dailyColors] {
            precondition(colors[0].greenComponent > max(colors[0].redComponent, colors[0].blueComponent))
            precondition(colors[1].redComponent > colors[1].greenComponent && colors[1].greenComponent > colors[1].blueComponent)
            precondition(colors[2].redComponent > max(colors[2].greenComponent, colors[2].blueComponent))
        }
        precondition(weeklyColors[1] != dailyColors[1] && weeklyColors[2] != dailyColors[2])
        precondition(weeklyColors[3] == dailyColors[3])
        let dailyCaption = daily.map { background($0, caption: true) }
        let weeklyCaption = weekly.map { background($0, caption: true) }
        precondition(dailyCaption.allSatisfy { $0.blueComponent - $0.redComponent > 0.3 }, "\(dailyCaption)")
        precondition(weeklyCaption.allSatisfy { $0.redComponent - $0.blueComponent > 0.25 }, "\(weeklyCaption)")
        if let path = ProcessInfo.processInfo.environment["AI_USAGE_BAR_SMOKE_PREVIEW"] {
            let step = ceil((daily + weekly).map { $0.size.width }.max()! * 2) + 14
            let preview = NSImage(size: NSSize(width: step * 4, height: 120), flipped: false) { rect in
                NSColor(srgbRed: 0.89, green: 0.89, blue: 0.9, alpha: 1).setFill()
                rect.fill()
                for (row, images) in [daily, weekly].enumerated() {
                    for (index, image) in images.enumerated() {
                        image.draw(in: NSRect(x: 7 + CGFloat(index) * step, y: CGFloat(70 - row * 56),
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
