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
        print("Pace smoke passed")
    }
}
