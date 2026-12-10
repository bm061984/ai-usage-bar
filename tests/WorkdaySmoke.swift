import Foundation

@main
struct WorkdaySmoke {
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23))!
        let start = midnight.addingTimeInterval(9 * 3600).timeIntervalSince1970
        let schedule = WorkSchedule(startHour: 9, hours: 10)
        let reset = midnight.timeIntervalSince1970 + 7 * 86_400
        let mode = ManualResetWeek(accountKey: "account", startedAt: start, initialReset: reset, initialUsed: 20)
        let initial = mode.plan(for: "account", reset: reset, now: start)!
        precondition(initial.deadline == start + 84 * 3600 && initial.startingUsed == 20 && initial.expectsManualReset)
        precondition(mode.plan(for: "other", reset: reset, now: start) == nil)
        let resetAfterManualReset = initial.deadline + WeeklyUsage.duration
        let afterReset = mode.plan(for: "account", reset: resetAfterManualReset, now: initial.deadline)!
        precondition(afterReset.start == initial.deadline && afterReset.deadline == mode.endsAt && !afterReset.expectsManualReset)
        precondition(mode.plan(for: "account", reset: resetAfterManualReset, now: mode.endsAt) == nil)
        let accelerated = schedule.quotaPlan(from: initial.start, to: initial.deadline, startingUsed: initial.startingUsed,
                                             weekendFraction: 1, calendar: calendar)
        precondition(accelerated.first?.used == 20 && accelerated.last?.used == 100)
        precondition(accelerated.last?.at == initial.deadline)
        precondition(zip(accelerated, accelerated.dropFirst()).allSatisfy { $0.used <= $1.used })
        let scheduledReset = start + 24 * 3600
        let lateStart = ManualResetWeek(accountKey: "account", startedAt: start, initialReset: scheduledReset, initialUsed: 30)
        precondition(lateStart.plan(for: "account", reset: scheduledReset, now: start)?.deadline == scheduledReset)
        let afterScheduled = lateStart.plan(for: "account", reset: scheduledReset + WeeklyUsage.duration, now: scheduledReset)!
        precondition(afterScheduled.deadline == lateStart.midpoint && afterScheduled.expectsManualReset)
        let plan = schedule.weeklyPlan(endingAt: reset, weekendFraction: 0.3, calendar: calendar)
        precondition(plan.first?.used == 0 && plan.last?.used == 100)
        let fridayEnd = start + 4 * 86_400 + 10 * 3600
        let saturdayEnd = fridayEnd + 86_400
        let fridayPlan = plan.first { $0.at == fridayEnd }!.used
        let saturdayPlan = plan.first { $0.at == saturdayEnd }!.used
        precondition(abs(fridayPlan - 500 / 5.6) < 0.0001)
        precondition(abs(saturdayPlan - fridayPlan - 30 / 5.6) < 0.0001)

        var history = WeeklyUsage(reset: reset)
        history.observe(WorkSample(used: 15, at: start, reset: reset, duration: WeeklyUsage.duration))
        history.observe(WorkSample(used: 17, at: start + 900, reset: reset + 1, duration: WeeklyUsage.duration))
        history.observe(WorkSample(used: 99, at: start, reset: reset, duration: WeeklyUsage.duration))
        history = try JSONDecoder().decode(WeeklyUsage.self, from: JSONEncoder().encode(history))
        precondition(history.points.map(\.used) == [15, 17])
        history.observe(WorkSample(used: 1, at: start + 1800, reset: reset, duration: WeeklyUsage.duration))
        precondition(history.points.map(\.used) == [15, 17, 1])
        history.observe(WorkSample(used: 2, at: reset + 60, reset: reset + WeeklyUsage.duration, duration: WeeklyUsage.duration))
        precondition(history.reset == reset + WeeklyUsage.duration && history.points.map(\.used) == [2])

        var ledger = WorkLedger()
        func delta(_ hours: Double) -> TimeInterval { hours * 3600 }
        func sample(_ hours: Double, used: Double, resetAt: TimeInterval? = nil) -> WorkProgress? {
            let now = start + delta(hours)
            let reading = WorkSample(used: used, at: now, reset: resetAt ?? reset, duration: 7 * 86_400)
            ledger.observe("codex.primary", sample: reading, schedule: schedule, calendar: calendar)
            return ledger.progress("codex.primary", sample: reading, now: now, schedule: schedule,
                                   weekendFraction: 0.3, calendar: calendar)
        }
        precondition(sample(-0.1, used: 0)?.dayRemainingPercent == 100)
        let opening = sample(0, used: 0)!
        precondition(opening.dayRemainingPercent == 100)
        precondition(abs(opening.dayLimit - 100 / 5.6) < 0.0001)
        precondition(sample(1, used: 4)?.exceeded == false)
        let morning = sample(2, used: 5)!
        precondition(!morning.exceeded && abs(morning.dayRemainingPercent! - 72) < 0.0001)
        let reading = WorkSample(used: 5, at: start + delta(2), reset: reset, duration: 7 * 86_400)
        let laterWithoutReading = ledger.progress("codex.primary", sample: reading, now: start + delta(2.5), schedule: schedule,
                                                      weekendFraction: 0.3, calendar: calendar)
        precondition(laterWithoutReading?.dayRemainingPercent == morning.dayRemainingPercent)
        // A checkpoint saved by the previous version still carries the retired block fields.
        var saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ledger)) as! [String: Any]
        var checkpoints = saved["checkpoints"] as! [String: [String: Any]]
        checkpoints["codex.primary"]?.removeValue(forKey: "lastUsed")
        checkpoints["codex.primary"]?["workStart"] = start
        checkpoints["codex.primary"]?["segmentIndex"] = 1
        checkpoints["codex.primary"]?["segmentUsed"] = 0
        saved["checkpoints"] = checkpoints
        ledger = try JSONDecoder().decode(WorkLedger.self, from: JSONSerialization.data(withJSONObject: saved))
        precondition(sample(2.5, used: 5)?.dayRemainingPercent == morning.dayRemainingPercent)
        precondition(sample(3, used: 10)?.exceeded == false)
        precondition(sample(3.5, used: 20)?.exceeded == true)
        let afterWork = sample(11, used: 21)!
        precondition(afterWork.exceeded && afterWork.dayRemainingPercent! < 0)
        let newReset = start + delta(11.1) + 7 * 86_400
        precondition(sample(11.1, used: 0, resetAt: newReset)?.dayUsed == 0)
        precondition(sample(24, used: 2, resetAt: newReset)?.dayUsed == 0)
        let short = WorkSample(used: 10, at: start, reset: start + 3600, duration: 5 * 3600)
        ledger.observe("codex.secondary", sample: short, schedule: schedule, calendar: calendar)
        precondition(ledger.progress("codex.secondary", sample: short, now: start, schedule: schedule,
                                     weekendFraction: 0.3, calendar: calendar) == nil)

        let saturday = start + 5 * 86_400
        let weekend = WorkSample(used: 50, at: saturday, reset: reset, duration: 7 * 86_400)
        ledger.observe("grok.weekly", sample: weekend, schedule: schedule, calendar: calendar)
        let weekendPlan = ledger.progress("grok.weekly", sample: weekend, now: saturday, schedule: schedule,
                                          weekendFraction: 0.3, calendar: calendar)!
        precondition(abs(weekendPlan.dayLimit - 25) < 0.0001)

        // Friday to Thursday 02:00: Thursday has no working time before reset.
        let friday = start + 4 * 86_400
        let earlyReset = start + 10 * 86_400 - 7 * 3600
        let workKey = "codex.primary"
        let first = WorkSample(used: 6, at: friday, reset: earlyReset, duration: 7 * 86_400)
        ledger.observe(workKey, sample: first, schedule: schedule, calendar: calendar)
        let next = WorkSample(used: 7, at: friday + 3600, reset: earlyReset, duration: 7 * 86_400)
        ledger.observe(workKey, sample: next, schedule: schedule, calendar: calendar)
        let corrected = ledger.progress(workKey, sample: next, now: next.at, schedule: schedule,
                                        weekendFraction: 0.3, calendar: calendar)!
        precondition(abs(corrected.dayLimit - 94 / 4.6) < 0.0001, "Only working hours should consume the daily allocation")
        precondition(abs(corrected.dayUsed - 1) < 0.0001)
        precondition(abs(corrected.dayRemaining - (94 / 4.6 - 1)) < 0.0001)
        let middayReset = friday + 5 * 3600
        precondition(schedule.budgetToday(used: 7, reset: middayReset, duration: 7 * 86_400,
                                           from: next.at, weekendFraction: 0.3, calendar: calendar) == 93)
        precondition(schedule.budgetToday(used: 7, reset: earlyReset, duration: 7 * 86_400,
                                           from: friday + 11 * 3600, weekendFraction: 0.3, calendar: calendar) == 0)
        let saturdayBeforeWork = saturday - 8 * 3600
        let saturdayAllowance = schedule.budgetToday(used: 10, reset: earlyReset, duration: 7 * 86_400,
                                                     from: saturdayBeforeWork, weekendFraction: 0.3, calendar: calendar)!
        precondition(abs(saturdayAllowance - 7.5) < 0.0001)
        let nightKey = "codex.night"
        func nightSample(_ minutes: Double, _ used: Double) -> WorkProgress? {
            let at = midnight.timeIntervalSince1970 + 86_400 + minutes * 60
            let reading = WorkSample(used: used, at: at, reset: reset, duration: 7 * 86_400)
            ledger.observe(nightKey, sample: reading, schedule: schedule, calendar: calendar)
            return ledger.progress(nightKey, sample: reading, now: at, schedule: schedule,
                                   weekendFraction: 0.3, calendar: calendar)
        }
        precondition(nightSample(-2, 10)?.dayUsed == 0)
        ledger = try JSONDecoder().decode(WorkLedger.self, from: JSONEncoder().encode(ledger))
        precondition(nightSample(3, 12)?.dayUsed == 2)
        precondition(nightSample(120, 14)?.dayUsed == 4)
        precondition(nightSample(540, 14)?.dayUsed == 4)
        precondition(nightSample(1500, 18)?.dayUsed == 0) // No attribution across a long gap.
        print("Workday smoke passed")
    }
}
