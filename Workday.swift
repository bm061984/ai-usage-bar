import Foundation

struct WorkSchedule: Codable, Equatable {
    static let startOptions = Array(6...12)
    static let durationOptions = [8, 10, 12]
    static let segmentCount = 4

    let startHour: Int
    let hours: Int

    func start(on day: Date, calendar: Calendar) -> TimeInterval? {
        calendar.date(bySettingHour: startHour, minute: 0, second: 0, of: day)?.timeIntervalSince1970
    }

    var segmentDuration: TimeInterval { Double(hours * 3_600) / Double(Self.segmentCount) }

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

    func segment(at time: TimeInterval, start: TimeInterval) -> Int? {
        let offset = time - start
        guard offset >= 0, offset < segmentDuration * Double(Self.segmentCount) else { return nil }
        return Int(offset / segmentDuration) + 1
    }
}

enum WorkSignal: Int, Comparable {
    case none, segmentAhead, dailyExceeded

    static func < (lhs: WorkSignal, rhs: WorkSignal) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct WorkSample {
    let used: Double
    let at: TimeInterval
    let reset: TimeInterval
    let duration: TimeInterval
}

struct WorkProgress {
    struct Segment {
        let index: Int
        let end: TimeInterval
        let used: Double
        let limit: Double
    }
    let baselineAt: TimeInterval
    let dayUsed: Double
    let dayLimit: Double
    let windowRemaining: Double
    let segment: Segment?

    var dayRemaining: Double { max(0, min(windowRemaining, dayLimit - dayUsed)) }
    var dayRemainingPercent: Double? {
        guard dayLimit > 0 else { return nil }
        if abs(dayLimit - dayUsed) <= 1e-9 { return 0 }
        return (dayLimit - dayUsed) / dayLimit * 100
    }

    var signal: WorkSignal {
        let tolerance = 1e-9
        if dayUsed - dayLimit > tolerance { return .dailyExceeded }
        if let segment, segment.used - segment.limit > tolerance { return .segmentAhead }
        return .none
    }
}

struct WorkLedger: Codable {
    private struct Checkpoint: Codable {
        let workStart: TimeInterval
        let schedule: WorkSchedule
        let reset: TimeInterval
        let duration: TimeInterval
        let baselineAt: TimeInterval
        let baselineUsed: Double
        var lastAt: TimeInterval
        var segmentIndex: Int?
        var segmentUsed: Double?

        func matches(start: TimeInterval, schedule: WorkSchedule, sample: WorkSample) -> Bool {
            workStart == start && self.schedule == schedule && duration == sample.duration
                && abs(reset - sample.reset) <= 60 && sample.at < reset
        }
    }

    // One checkpoint per provider/window, not a history of usage.
    private var checkpoints: [String: Checkpoint] = [:]

    mutating func observe(_ key: String, sample: WorkSample, schedule: WorkSchedule, calendar: Calendar = .current) {
        guard Pace.usesDailyBudget(sample.duration), (0...100).contains(sample.used),
              sample.reset > sample.at, sample.reset - sample.at <= sample.duration + 60,
              let start = schedule.start(on: Date(timeIntervalSince1970: sample.at), calendar: calendar), sample.at >= start else { return }
        if let last = checkpoints[key], sample.at < last.lastAt { return }
        let segment = schedule.segment(at: sample.at, start: start)
        var checkpoint: Checkpoint
        if let existing = checkpoints[key], existing.matches(start: start, schedule: schedule, sample: sample), sample.used >= existing.baselineUsed {
            checkpoint = existing
        } else {
            checkpoint = Checkpoint(workStart: start, schedule: schedule, reset: sample.reset, duration: sample.duration,
                                    baselineAt: sample.at, baselineUsed: sample.used, lastAt: sample.at)
        }
        if checkpoint.segmentIndex != segment || sample.used < (checkpoint.segmentUsed ?? 0) {
            checkpoint.segmentIndex = segment
            checkpoint.segmentUsed = segment == nil ? nil : sample.used
        }
        checkpoint.lastAt = sample.at
        checkpoints[key] = checkpoint
    }

    func progress(_ key: String, sample: WorkSample, now: TimeInterval, schedule: WorkSchedule,
                  weekendFraction: Double, calendar: Calendar = .current) -> WorkProgress? {
        guard let checkpoint = checkpoints[key], sample.at == checkpoint.lastAt, now >= sample.at, now < sample.reset,
              let start = schedule.start(on: Date(timeIntervalSince1970: now), calendar: calendar),
              checkpoint.matches(start: start, schedule: schedule, sample: sample) else { return nil }
        let dayStart = calendar.startOfDay(for: Date(timeIntervalSince1970: now)).timeIntervalSince1970
        let budgetStart = max(dayStart, checkpoint.reset - sample.duration)
        guard let dayLimit = schedule.budgetToday(used: checkpoint.baselineUsed, reset: checkpoint.reset,
                                                  duration: sample.duration, from: budgetStart,
                                                  weekendFraction: weekendFraction, calendar: calendar) else { return nil }
        var segment: WorkProgress.Segment?
        if let current = schedule.segment(at: now, start: start), current == checkpoint.segmentIndex,
           let baseline = checkpoint.segmentUsed {
            let end = min(start + Double(current) * schedule.segmentDuration, sample.reset)
            segment = .init(index: current, end: end, used: max(0, sample.used - baseline),
                            limit: dayLimit / Double(WorkSchedule.segmentCount))
        }
        return WorkProgress(baselineAt: checkpoint.baselineAt, dayUsed: max(0, sample.used - checkpoint.baselineUsed),
                            dayLimit: dayLimit, windowRemaining: 100 - sample.used, segment: segment)
    }
}
