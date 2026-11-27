import Foundation

struct WorkSchedule: Codable, Equatable {
    static let startOptions = Array(6...12)
    static let durationOptions = [8, 10, 12]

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
        var cursor = calendar.startOfDay(for: Date(timeIntervalSince1970: from))
        var total = 0.0
        var today = 0.0
        var first = true
        let workSeconds = Double(hours * 3600)
        while cursor.timeIntervalSince1970 < reset,
              let day = calendar.dateInterval(of: .day, for: cursor), day.end > cursor {
            if let start = start(on: cursor, calendar: calendar) {
                let elapsed = max(0, min(reset, day.end.timeIntervalSince1970, start + workSeconds) - max(from, start))
                let weight = Self.isWeekend(cursor, calendar: calendar) ? weekendFraction : 1
                let share = weight * elapsed / workSeconds
                total += share
                if first { today = share }
            }
            first = false
            cursor = day.end
        }
        return total > 0 ? (100 - used) * min(1, today / total) : 0
    }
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
