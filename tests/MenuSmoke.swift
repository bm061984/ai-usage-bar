import AppKit

@main
struct MenuSmoke {
    @MainActor static func main() {
        _ = NSApplication.shared
        let domain = "app.aiusagebar.menu-smoke.\(UUID().uuidString)"
        let storage = UserDefaults(suiteName: domain)!
        defer { storage.removePersistentDomain(forName: domain) }
        storage.set(true, forKey: "provider.grok")
        let (menu, delegate) = menuSmokeFixture(storage: storage)
        defer { withExtendedLifetime(delegate) {} }
        let root = menu.items.filter { !$0.isSeparatorItem }
        guard root.count == 5 else { print("Unexpected extra items in the quota menu"); exit(1) }
        precondition(menu.item(withTitle: "About AI Usage Bar")?.action != nil)
        let (missingMenu, missingDelegate) = menuSmokeFixture(storage: storage, codexInstalled: false)
        withExtendedLifetime(missingDelegate) {
            precondition(missingMenu.item(withTitle: "Install the Codex CLI to see Codex usage") != nil)
            precondition(missingMenu.items.allSatisfy { $0.view == nil })
        }
        let settings = root[2].submenu!
        let routes = settings.item(withTitle: "Quota connection")!.submenu!
        for provider in ["Codex", "Grok"] {
            let options = routes.item(withTitle: provider)!.submenu!
            precondition(options.item(withTitle: "System route")?.state == .on)
            precondition(options.item(withTitle: "Direct")?.action != nil)
            precondition(options.item(withTitle: "Custom proxy…")?.action != nil)
        }
        precondition(settings.item(withTitle: "Grok") == nil)
        precondition(storage.bool(forKey: "provider.grok"))
        let (installedMenu, installedDelegate) = menuSmokeFixture(storage: storage, grokInstalled: true)
        withExtendedLifetime(installedDelegate) {
            precondition(installedMenu.item(withTitle: "Settings")?.submenu?.item(withTitle: "Grok")?.state == .on)
            precondition(installedMenu.items.compactMap(\.view).contains { labels($0).first == "Grok" })
        }
        storage.removeObject(forKey: "provider.grok")
        precondition(labels(root[0].view!) == ["Codex", "Weekly quota left: — · Resets: —",
                                               "Can still spend today: — of weekly quota", "Daily budget left: —", "Manual resets banked: 1"])
        precondition(settings.items.contains(where: { $0.title == "Launch at Login" }))
        precondition(settings.items.contains(where: { $0.title == "Subscriptions" }))
        precondition(!settings.items.contains { $0.title.hasPrefix("Workday") })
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
        precondition(menu.item(withTitle: "Настройки")!.submenu!.items.allSatisfy { !$0.title.hasPrefix("Рабочий день") })
        let provider = menu.item(withTitle: "Настройки")!.submenu!.item(withTitle: "Codex")!
        precondition(NSApp.sendAction(provider.action!, to: provider.target, from: provider))
        precondition(!storage.bool(forKey: "provider.codex"))
        precondition(menu.items.allSatisfy { $0.view == nil })
        checkBadgeModes(storage: storage)
        checkWeekendPlan(storage: storage)
        checkAccountHistory()
        checkManualResetWeek()
        checkBadgePalettes()
        checkWakeRecovery(storage: storage)
        print("Menu smoke passed")
    }

    @MainActor private static func checkManualResetWeek() {
        let domain = "app.aiusagebar.reset-week-smoke.\(UUID().uuidString)"
        let storage = UserDefaults(suiteName: domain)!
        defer { storage.removePersistentDomain(forName: domain) }
        let preferences = MenuPreferences(storage: storage)
        preferences.chooseWeekendPercent(100)
        let (menu, _, show) = accountSmokeFixture(storage: storage)
        func option() -> NSMenuItem {
            menu.item(withTitle: "Settings")!.submenu!.item(withTitle: "Codex manual-reset plan (one week)")!
        }
        show(0, 20, "first")
        let standardBudget = labels(menu.items[0].view!)[2]
        precondition(option().isEnabled)
        let item = option()
        precondition(NSApp.sendAction(item.action!, to: item.target, from: item))
        precondition(option().state == .on)
        let accelerated = labels(menu.items[0].view!)
        precondition(accelerated.contains { $0.hasPrefix("Manual reset target:") })
        precondition(accelerated[3] != standardBudget)
        show(60, 20, "other")
        precondition(!labels(menu.items[0].view!).contains { $0.hasPrefix("Manual reset target:") })
        show(WeeklyUsage.duration, nil, nil)
        precondition(option().state == .off && preferences[manualResetWeek: "codex"] == nil)
        storage.set(false, forKey: "provider.codex")
        let (grokMenu, _, showGrok) = grokResetSmokeFixture(storage: storage)
        showGrok(0, 20, nil)
        let grokOption = grokMenu.item(withTitle: "Settings")!.submenu!.item(withTitle: "Grok manual-reset plan (one week)")!
        precondition(grokOption.isEnabled)
        precondition(NSApp.sendAction(grokOption.action!, to: grokOption.target, from: grokOption))
        precondition(preferences[manualResetWeek: "grok"] != nil && preferences[manualResetWeek: "codex"] == nil)
        precondition(labels(grokMenu.items[0].view!).contains { $0.hasPrefix("Manual reset target:") })
        showGrok(WeeklyUsage.duration, nil, nil)
        precondition(preferences[manualResetWeek: "grok"] == nil)
    }

    @MainActor private static func checkAccountHistory() {
        let domain = "app.aiusagebar.account-smoke.\(UUID().uuidString)"
        let storage = UserDefaults(suiteName: domain)!
        defer { storage.removePersistentDomain(forName: domain) }
        let (menu, _, show) = accountSmokeFixture(storage: storage)
        func overview() -> [String] { labels(menu.items[0].view!) }
        func chartValue(_ view: NSView) -> String? {
            if view.accessibilityLabel() == "Weekly quota used, plan and actual" {
                return view.accessibilityValue() as? String
            }
            return view.subviews.lazy.compactMap(chartValue).first
        }
        func displayedActual() -> String? { chartValue(menu.items[0].view!) }

        // Two accounts share exactly the same weekly reset time.
        show(0, 20, "first")
        show(60, 25, "first")
        precondition(overview().contains("Daily budget left: 69%"))
        precondition(displayedActual() == "25.0%")
        show(120, 40, "second")
        precondition(overview()[1].hasPrefix("Weekly quota left: 60%"))
        precondition(overview().contains("Daily budget left: 100%"))
        precondition(displayedActual() == "40.0%")
        show(180, 26, "first")
        precondition(overview()[1].hasPrefix("Weekly quota left: 74%"))
        precondition(overview().contains("Daily budget left: 63%"))
        precondition(displayedActual() == "26.0%")
        show(240, 33, nil)
        precondition(overview()[1].hasPrefix("Weekly quota left: 67%"))
        precondition(overview().contains("Daily budget left: —"))

        precondition(displayedActual() == nil)

        let data = storage.data(forKey: "weeklyUsageHistory")!
        let history = try! JSONDecoder().decode([String: WeeklyUsage].self, from: data)
        precondition(history["codex.first"]?.points.map(\.used) == [20, 25, 26])
        precondition(history["codex.second"]?.points.map(\.used) == [40])
        precondition(history.count == 2)
    }

    private static func labels(_ view: NSView) -> [String] {
        (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap(labels)
    }

    @MainActor private static func checkWakeRecovery(storage: UserDefaults) {
        let (menu, button, delegate) = wakeSmokeFixture(storage: storage)
        defer { withExtendedLifetime(delegate) {} }
        precondition(button.toolTip?.contains("Daily budget left: 100%") == true)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
        let deadline = Date().addingTimeInterval(3)
        while button.toolTip?.contains("Daily budget left: ~100%") != true, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(button.toolTip?.contains("Daily budget left: ~100%") == true)
        let staleLabels = labels(menu.items[0].view!)
        precondition(staleLabels.contains { $0.hasPrefix("Stale data · Last successful reading:") })
        precondition(staleLabels.contains { $0.hasPrefix("Weekly quota left: 80%") })
        while button.toolTip?.contains("Daily budget left: 100%") != true, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(button.toolTip?.contains("Daily budget left: 100%") == true,
                     "Wake must refresh and recover from a transient first poll failure")
        precondition(!labels(menu.items[0].view!).contains { $0.hasPrefix("Stale data") })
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
        expect("Daily budget left: ~-25%")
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
        func background(_ image: NSImage) -> NSColor {
            let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
            let inset = bitmap.pixelsWide * 2 / Int(image.size.width)
            return bitmap.colorAt(x: inset, y: bitmap.pixelsHigh / 2)!.usingColorSpace(.sRGB)!
        }
        func hasMarker(_ image: NSImage, matching: (NSColor) -> Bool) -> Bool {
            let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
            let scale = bitmap.pixelsWide / Int(image.size.width)
            var matches = 0
            for y in (2 * scale)..<(9 * scale) {
                for x in (bitmap.pixelsWide / 2)..<(bitmap.pixelsWide - 2 * scale) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if matching(color) { matches += 1 }
                }
            }
            return matches >= 3 * scale * scale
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

        let number = NSAttributedString(string: "100%", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)])
        let oldWidth = 15 + max(25, ceil(number.size().width) + 8)
        precondition(daily[0].size.width < oldWidth, "Overlapping marker should take less space than the side strip")
        print("100% badge width: \(oldWidth) → \(daily[0].size.width) pt")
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
        precondition(daily.allSatisfy { image in hasMarker(image) {
            $0.blueComponent - $0.redComponent > 0.25 && $0.blueComponent - $0.greenComponent > 0.15
        } })
        precondition(weekly.allSatisfy { image in hasMarker(image) {
            $0.redComponent < 0.55 && $0.redComponent - $0.greenComponent > 0.1 && $0.greenComponent - $0.blueComponent > 0.1
        } })
    }
}
