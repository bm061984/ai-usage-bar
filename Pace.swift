import Foundation

enum Pace: Int {
    case unknown, safe, close, risk

    static func estimate(used: Double, reset: TimeInterval?, duration: TimeInterval?, now: TimeInterval,
                         weekendFraction: Double = 1, calendar: Calendar = .current,
                         planningStart: TimeInterval? = nil, planningDeadline: TimeInterval? = nil) -> Pace {
        guard (0...100).contains(used), let reset, let duration, duration.isFinite, duration > 0,
              (0...1).contains(weekendFraction), reset > now, reset - now <= duration + 60 else { return .unknown }
        if used >= 100 { return .risk }
        let deadline = planningDeadline ?? reset
        if deadline <= now { return .risk }
        if used == 0 { return .safe }
        let start = min(now, planningStart ?? reset - duration)
        let elapsed = usesDailyBudget(duration)
            ? weightedDays(from: start, to: now, weekendFraction: weekendFraction, calendar: calendar) : now - start
        let left = usesDailyBudget(duration)
            ? weightedDays(from: now, to: deadline, weekendFraction: weekendFraction, calendar: calendar) : deadline - now
        if left == 0 { return .safe }
        guard elapsed > 0 else { return .unknown }
        let runway = elapsed * (100 - used) / used
        if runway < left { return .risk }
        if runway <= left * 1.2 { return .close }
        return .safe
    }

    static func availableToday(used: Double, reset: TimeInterval?, duration: TimeInterval?, now: TimeInterval,
                               weekendFraction: Double, calendar: Calendar = .current) -> Double? {
        guard (0...100).contains(used), (0...1).contains(weekendFraction), let reset, let duration,
              usesDailyBudget(duration), reset > now, reset - now <= duration + 60,
              let day = calendar.dateInterval(of: .day, for: Date(timeIntervalSince1970: now)) else { return nil }
        let left = weightedDays(from: now, to: reset, weekendFraction: weekendFraction, calendar: calendar)
        guard left > 0 else { return 0 }
        let today = weightedDays(from: now, to: min(reset, day.end.timeIntervalSince1970),
                                 weekendFraction: weekendFraction, calendar: calendar)
        return (100 - used) * min(1, today / left)
    }

    static func usesDailyBudget(_ duration: TimeInterval) -> Bool {
        (7 * 86_400...366 * 86_400).contains(duration)
    }

    private static func weightedDays(from start: TimeInterval, to end: TimeInterval,
                                     weekendFraction: Double, calendar: Calendar) -> Double {
        var cursor = Date(timeIntervalSince1970: start)
        let end = Date(timeIntervalSince1970: end)
        var sum = 0.0
        while cursor < end, let day = calendar.dateInterval(of: .day, for: cursor), day.end > cursor {
            let next = min(end, day.end)
            let weekday = calendar.component(.weekday, from: cursor)
            let weight = weekday == 1 || weekday == 7 ? weekendFraction : 1
            sum += weight * next.timeIntervalSince(cursor) / day.duration
            cursor = next
        }
        return sum
    }
}

func grokReset(_ text: String, measuredAt: TimeInterval, zone: TimeZone = .current) -> TimeInterval? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let year = calendar.component(.year, from: Date(timeIntervalSince1970: measuredAt))
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = zone
    formatter.calendar = calendar
    formatter.dateFormat = text.hasSuffix("AM") || text.hasSuffix("PM") ? "yyyy MMMM d, h:mm a" : "yyyy MMMM d, HH:mm"
    for candidate in [year, year + 1] {
        guard let timestamp = formatter.date(from: "\(candidate) \(text)")?.timeIntervalSince1970 else { continue }
        if timestamp > measuredAt, timestamp - measuredAt <= 7 * 86_400 + 60 { return timestamp }
    }
    return nil
}
