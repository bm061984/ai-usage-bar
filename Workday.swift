import Foundation

struct WorkSchedule: Codable, Equatable {
    static let startOptions = Array(6...12)
    static let durationOptions = [8, 10, 12, 13]

    let startHour: Int
    let hours: Int

    func start(on day: Date, calendar: Calendar) -> TimeInterval? {
        calendar.date(bySettingHour: startHour, minute: 0, second: 0, of: day)?.timeIntervalSince1970
    }

    static func isWeekend(_ day: Date, calendar: Calendar) -> Bool {
        let weekday = calendar.component(.weekday, from: day)
        return weekday == 1 || weekday == 7
    }

    func budgetToday(used: Double, reset: TimeInterval?, duration: TimeInterval?, from: TimeInterval,
                     weekendFraction: Double, calendar: Calendar = .current) -> Double? {
        guard let reset, let duration, Pace.usesDailyBudget(duration), reset > from, reset - from <= duration + 60,
              (0...100).contains(used), (0...1).contains(weekendFraction) else { return nil }
        let segments = workSegments(from: from, to: reset, weekendFraction: weekendFraction, calendar: calendar)
        let total = segments.reduce(0) { $0 + $1.weight }
        let dayEnd = calendar.dateInterval(of: .day, for: Date(timeIntervalSince1970: from))?.end.timeIntervalSince1970 ?? from
        let today = segments.prefix { $0.start < dayEnd }.reduce(0) { $0 + $1.weight }
        return total > 0 ? (100 - used) * min(1, today / total) : 0
    }

    private func workSegments(from: TimeInterval, to: TimeInterval, weekendFraction: Double,
                              calendar: Calendar) -> [(start: TimeInterval, end: TimeInterval, weight: Double)] {
        var segments: [(start: TimeInterval, end: TimeInterval, weight: Double)] = []
        var cursor = calendar.startOfDay(for: Date(timeIntervalSince1970: from))
        let workSeconds = Double(hours * 3600)
        while cursor.timeIntervalSince1970 < to,
              let day = calendar.dateInterval(of: .day, for: cursor), day.end > cursor {
            if let start = start(on: cursor, calendar: calendar) {
                let lower = max(from, start)
                let upper = min(to, day.end.timeIntervalSince1970, start + workSeconds)
                let rate = Self.isWeekend(cursor, calendar: calendar) ? weekendFraction : 1
                if upper > lower && rate > 0 {
                    segments.append((lower, upper, rate * (upper - lower) / workSeconds))
                }
            }
            cursor = day.end
        }
        return segments
    }

    func weeklyPlan(endingAt reset: TimeInterval, weekendFraction: Double,
                    calendar: Calendar = .current) -> [QuotaPoint] {
        quotaPlan(from: reset - WeeklyUsage.duration, to: reset, startingUsed: 0,
                  weekendFraction: weekendFraction, calendar: calendar)
    }

    func quotaPlan(from start: TimeInterval, to reset: TimeInterval, startingUsed: Double,
                   weekendFraction: Double, calendar: Calendar = .current) -> [QuotaPoint] {
        let segments = workSegments(from: start, to: reset, weekendFraction: weekendFraction, calendar: calendar)
        let total = segments.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return [] }
        var plan = [QuotaPoint(at: start, used: startingUsed)]
        let quotaPerWeight = (100 - startingUsed) / total
        var used = startingUsed
        for segment in segments {
            plan.append(QuotaPoint(at: segment.start, used: used))
            used = min(100, used + segment.weight * quotaPerWeight)
            plan.append(QuotaPoint(at: segment.end, used: used))
        }
        plan.append(QuotaPoint(at: reset, used: 100))
        return plan
    }
}

struct ManualResetWeek: Codable {
    let accountKey: String
    let startedAt: TimeInterval
    let initialReset: TimeInterval
    let initialUsed: Double

    var midpoint: TimeInterval { startedAt + WeeklyUsage.duration / 2 }
    var endsAt: TimeInterval { startedAt + WeeklyUsage.duration }

    func plan(for account: String?, reset: TimeInterval, now: TimeInterval) -> ResetQuotaPlan? {
        guard account == accountKey, now >= startedAt, now < endsAt else { return nil }
        if abs(reset - initialReset) <= 60 {
            return ResetQuotaPlan(start: startedAt, deadline: min(midpoint, reset), startingUsed: initialUsed, expectsManualReset: midpoint < reset)
        }
        let start = max(startedAt, reset - WeeklyUsage.duration)
        if abs(start - initialReset) <= 60, start < midpoint {
            return ResetQuotaPlan(start: start, deadline: midpoint, startingUsed: 0, expectsManualReset: true)
        }
        return ResetQuotaPlan(start: start, deadline: min(endsAt, reset), startingUsed: 0, expectsManualReset: false)
    }
}

struct ResetQuotaPlan {
    let start: TimeInterval
    let deadline: TimeInterval
    let startingUsed: Double
    let expectsManualReset: Bool
}

struct WorkSample {
    let used: Double
    let at: TimeInterval
    let reset: TimeInterval
    let duration: TimeInterval
}

struct WorkProgress {
    let baselineAt: TimeInterval
    let dayUsed: Double
    let dayLimit: Double
    let windowRemaining: Double

    var dayRemaining: Double { max(0, min(windowRemaining, dayLimit - dayUsed)) }
    var dayRemainingPercent: Double? {
        guard dayLimit > 0 else { return nil }
        if abs(dayLimit - dayUsed) <= 1e-9 { return 0 }
        return (dayLimit - dayUsed) / dayLimit * 100
    }

    var exceeded: Bool { dayUsed - dayLimit > 1e-9 }
}

struct WorkLedger: Codable {
    private struct Checkpoint: Codable {
        let schedule: WorkSchedule
        let reset: TimeInterval
        let duration: TimeInterval
        let baselineAt: TimeInterval
        let baselineUsed: Double
        var lastAt: TimeInterval
        // Optional so checkpoints written before calendar-day tracking still decode.
        var lastUsed: Double?

        func matches(schedule: WorkSchedule, sample: WorkSample) -> Bool {
            self.schedule == schedule && duration == sample.duration
                && abs(reset - sample.reset) <= 60 && sample.at < reset
        }
    }

    // One checkpoint per provider/window, not a history of usage.
    private var checkpoints: [String: Checkpoint] = [:]

    mutating func observe(_ key: String, sample: WorkSample, schedule: WorkSchedule, calendar: Calendar = .current) {
        guard Pace.usesDailyBudget(sample.duration), (0...100).contains(sample.used),
              sample.reset > sample.at, sample.reset - sample.at <= sample.duration + 60 else { return }
        if let last = checkpoints[key], sample.at < last.lastAt { return }

        let dayStart = calendar.startOfDay(for: Date(timeIntervalSince1970: sample.at)).timeIntervalSince1970
        var checkpoint: Checkpoint
        if let existing = checkpoints[key], existing.lastAt >= dayStart,
           existing.matches(schedule: schedule, sample: sample), sample.used >= existing.baselineUsed {
            checkpoint = existing
        } else {
            var baselineAt = sample.at
            var baselineUsed = sample.used
            // Attribute the delta across midnight to the new day only between nearby polls in the same window.
            if let previous = checkpoints[key], previous.lastAt < dayStart, sample.at - previous.lastAt <= 20 * 60,
               previous.matches(schedule: schedule, sample: sample), let used = previous.lastUsed, used <= sample.used {
                baselineAt = previous.lastAt
                baselineUsed = used
            }
            checkpoint = Checkpoint(schedule: schedule, reset: sample.reset, duration: sample.duration,
                                    baselineAt: baselineAt, baselineUsed: baselineUsed, lastAt: sample.at, lastUsed: sample.used)
        }

        checkpoint.lastAt = sample.at
        checkpoint.lastUsed = sample.used
        checkpoints[key] = checkpoint
    }

    func progress(_ key: String, sample: WorkSample, now: TimeInterval, schedule: WorkSchedule,
                  weekendFraction: Double, calendar: Calendar = .current) -> WorkProgress? {
        let dayStart = calendar.startOfDay(for: Date(timeIntervalSince1970: now)).timeIntervalSince1970
        guard let checkpoint = checkpoints[key], sample.at == checkpoint.lastAt, sample.at >= dayStart,
              now >= sample.at, now < sample.reset, checkpoint.matches(schedule: schedule, sample: sample) else { return nil }
        let budgetStart = max(dayStart, checkpoint.reset - sample.duration)
        guard let dayLimit = schedule.budgetToday(used: checkpoint.baselineUsed, reset: checkpoint.reset,
                                                  duration: sample.duration, from: budgetStart,
                                                  weekendFraction: weekendFraction, calendar: calendar) else { return nil }
        return WorkProgress(baselineAt: checkpoint.baselineAt, dayUsed: max(0, sample.used - checkpoint.baselineUsed),
                            dayLimit: dayLimit, windowRemaining: 100 - sample.used)
    }
}


struct QuotaPoint: Codable {
    let at: TimeInterval
    let used: Double
}

struct WeeklyUsage: Codable {
    static let duration: TimeInterval = 7 * 86_400
    private(set) var reset: TimeInterval
    private(set) var points: [QuotaPoint] = []

    init(reset: TimeInterval) {
        self.reset = reset
    }

    mutating func observe(_ sample: WorkSample) {
        guard sample.duration == Self.duration, (0...100).contains(sample.used),
              sample.at >= sample.reset - Self.duration, sample.at < sample.reset else { return }
        if let latest = points.last {
            guard sample.at > latest.at else { return }
            if abs(reset - sample.reset) > 60 || sample.at >= reset {
                points.removeAll()
            } else if sample.reset > reset {
                points.removeAll { $0.at < sample.reset - Self.duration }
            }
        }
        reset = sample.reset
        points.append(QuotaPoint(at: sample.at, used: sample.used))
        if points.count > 4096 { points.removeFirst(points.count - 4096) }
    }
}
