import Foundation

@main
struct PaceSmoke {
    static func main() {
        let now: TimeInterval = 1_800_000_000
        let day: TimeInterval = 86_400
        func pace(_ used: Double, _ remaining: TimeInterval) -> Pace {
            Pace.estimate(used: used, reset: now + remaining, duration: 7 * day, now: now)
        }
        precondition(pace(70, 2 * day) == .close)
        precondition(pace(70, 4 * day) == .risk)
        precondition(pace(70, day) == .safe)
        precondition(pace(100, day) == .risk)
        precondition(pace(0, 7 * day) == .safe)
        precondition(pace(0, 0) == .unknown)
        precondition(Pace.estimate(used: 5, reset: now + day, duration: nil, now: now) == .unknown)
        precondition(pace(10, 8 * day) == .unknown)
        let utc = TimeZone(secondsFromGMT: 0)!
        precondition(grokReset("January 2, 01:00", measuredAt: 1798675200, zone: utc) == 1798851600)
        precondition(grokReset("December 2, 23:10", measuredAt: 1798675200, zone: utc) == nil)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let monday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23))!.timeIntervalSince1970
        let friday = monday + 4 * day
        let reset = monday + 7 * day
        precondition(Pace.estimate(used: 65, reset: reset, duration: 7 * day, now: friday,
                                   weekendFraction: 1, calendar: calendar) == .risk)
        precondition(Pace.estimate(used: 65, reset: reset, duration: 7 * day, now: friday,
                                   weekendFraction: 0.3, calendar: calendar) == .safe)
        func available(_ time: TimeInterval, used: Double, weekend: Double = 0.3) -> Double? {
            Pace.availableToday(used: used, reset: reset, duration: 7 * day, now: time, weekendFraction: weekend, calendar: calendar)
        }
        precondition(abs(available(friday, used: 65)! - 21.875) < 0.0001)
        precondition(abs(available(friday + 0.5 * day, used: 65)! - (35 * 0.5 / 1.1)) < 0.0001)
        precondition(abs(available(friday + day, used: 65)! - 17.5) < 0.0001)
        precondition(available(friday + day, used: 65, weekend: 0) == 0)
        precondition(available(friday, used: 100) == 0)
        precondition(available(reset, used: 65) == nil)
        precondition(Pace.availableToday(used: 50, reset: friday + 3600, duration: 5 * 3600, now: friday,
                                         weekendFraction: 0.3, calendar: calendar) == nil)
        print("Pace smoke passed")
    }
}
