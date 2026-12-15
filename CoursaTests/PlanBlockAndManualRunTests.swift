//
//  PlanBlockAndManualRunTests.swift
//  CoursaTests
//
//  C16: plan blocks (complete → recap → next block), manual log / skip,
//  run reminders, max HR override, goal step order.
//  Dates are pinned; nothing touches the shared UserDefaults.
//

import Foundation
import Testing

@testable import Coursa

private let cal = Calendar.current

private func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 0) -> Date {
    var c = DateComponents()
    c.year = y; c.month = m; c.day = d; c.hour = hour
    return cal.date(from: c)!
}

private func addDays(_ d: Date, _ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: d)! }

/// Monday on or before `d` (the plan's weeks start on Monday).
private func monday(_ d: Date) -> Date {
    let start = cal.startOfDay(for: d)
    let weekday = cal.component(.weekday, from: start)  // 1 = Sunday
    return addDays(start, -((weekday + 5) % 7))
}

/// Monday 6 Jan 2025.
private let monday1 = day(2025, 1, 6)

private func onboarding(_ plan: Plan, _ days: Set<Int>, start: Date = monday1, fiveK: Int? = nil) -> OnboardingData {
    var o = OnboardingData()
    o.selectedPlan = plan
    o.trainingPrefs.selectedDays = days
    o.trainingPrefs.daysPerWeek = days.count
    o.startDate = start
    o.personalInfo.age = 30
    if let m = fiveK { o.personalBest = PersonalBest(distanceKm: 5, durationSeconds: m * 60) }
    return o
}

/// Marks runs as done at their target (Zone 2), or skipped.
private func finish(_ plan: GeneratedPlan, completing share: Double) -> GeneratedPlan {
    var p = plan
    let cut = Int((Double(p.runs.count) * share).rounded())
    for i in p.runs.indices {
        if i < cut {
            let sec = p.runs[i].template.targetDurationSec ?? 1800
            p.runs[i].status = .completed
            p.runs[i].actual.elapsedSec = sec
            p.runs[i].actual.distanceKm = Double(sec) / 420
            p.runs[i].actual.zoneDuration = [2: Double(sec)]
        } else {
            p.runs[i].status = .skipped
        }
    }
    return p
}

private func isolatedStore() -> (UserDefaultsPlanStore, () -> Void) {
    let name = "coursa.tests.\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    return (UserDefaultsPlanStore(defaults: d), { d.removePersistentDomain(forName: name) })
}

private func easyRun(_ date: Date, status: RunStatus = .planned, kind: RunKind = .easy) -> ScheduledRun {
    var r = ScheduledRun(
        date: date,
        template: RunTemplate(
            name: "Easy Run", kind: kind, focus: .base,
            targetDurationSec: 1800, targetDistanceKm: nil, targetHRZone: .z2, notes: nil
        )
    )
    r.status = status
    return r
}

// MARK: - Blocks

struct PlanBlockTests {

    @Test(arguments: [Plan.baseBuilder, .endurance, .speed, .halfMarathonPrep])
    func blockComplete_onlyWhenNothingLeftToRun(plan: Plan) throws {
        let generated = try #require(PlanMapper.generatePlan(from: onboarding(plan, [2, 4, 7])))
        let lastDay = try #require(generated.runs.map(\.date).max())

        #expect(!PlanMapper.isBlockComplete(generated, now: monday1))
        #expect(!PlanMapper.isBlockComplete(generated, now: lastDay))
        #expect(PlanMapper.isBlockComplete(generated, now: addDays(lastDay, 1)))
        // Everything resolved early also counts.
        #expect(PlanMapper.isBlockComplete(finish(generated, completing: 0.5), now: monday1))
    }

    @Test(arguments: [(Plan.baseBuilder, Plan.endurance), (.endurance, .halfMarathonPrep), (.speed, .speed)])
    func nextBlock_keepsHistory_andNumbersFromItsOwnStart(from: Plan, to: Plan) throws {
        let first = finish(try #require(PlanMapper.generatePlan(from: onboarding(from, [2, 4, 7]))), completing: 0.9)
        let lastDay = try #require(first.runs.map(\.date).max())
        let start = addDays(monday(lastDay), 7)  // next Monday

        let next = try #require(PlanMapper.nextBlock(
            after: first, goal: to, onboarding: onboarding(to, [2, 4, 7]), startDate: start
        ))

        #expect(next.plan == to)
        #expect(next.blockStartDate == start)
        #expect(PlanMapper.planStart(of: next) == start)
        // Old runs stay as history, unchanged.
        let completedBefore = first.runs.filter { $0.status == .completed }.map(\.id)
        #expect(Set(completedBefore).isSubset(of: Set(next.runs.map(\.id))))
        // The block only shows the new runs, all planned.
        let block = PlanMapper.blockRuns(of: next)
        #expect(!block.isEmpty)
        #expect(block.allSatisfy { $0.status == .planned && $0.date >= start })
        #expect(next.weeklyTargetMinutes?.count == PlanMapper.planLengthWeeks(for: to))
        #expect(PlanMapper.weekNumber(containing: start, in: next) == 1)
        #expect(!PlanMapper.isBlockComplete(next, now: start))
    }

    @Test
    func nextBlock_startsFromWhatTheRunnerReached() throws {
        let days: Set<Int> = [2, 4, 7]
        let first = try #require(PlanMapper.generatePlan(from: onboarding(.baseBuilder, days)))
        let done = finish(first, completing: 1)
        let fallback = days.count * 20

        let start = PlanMapper.nextBlockStartMinutes(after: done, days: days.count, fallback: fallback)
        let firstWeek = first.weeklyTargetMinutes?.first ?? 0
        let peak = first.weeklyTargetMinutes?.max() ?? 0
        #expect(start > firstWeek)               // they grew
        #expect(start <= peak)                   // 90% of best, not more
        // Nothing completed → fall back to the personal-best level.
        let none = finish(first, completing: 0)
        #expect(PlanMapper.nextBlockStartMinutes(after: none, days: days.count, fallback: fallback) == fallback)
    }

    @Test
    func adaptationAfterNextBlock_keepsTheBlockStart() throws {
        let first = finish(try #require(PlanMapper.generatePlan(from: onboarding(.baseBuilder, [2, 4, 7]))), completing: 1)
        let start = addDays(monday(first.runs.map(\.date).max() ?? monday1), 7)
        let next = try #require(PlanMapper.nextBlock(
            after: first, goal: .endurance, onboarding: onboarding(.endurance, [2, 4, 7]), startDate: start
        ))
        let regenerated = PlanMapper.regeneratePlan(existing: next, newSelectedDays: [1, 3, 5], today: start)
        #expect(regenerated.blockStartDate == start)
        #expect(PlanMapper.planStart(of: regenerated) == start)
    }

    @Test
    func firstBlock_hasNoBlockStart_andUsesFirstRunMonday() throws {
        let p = try #require(PlanMapper.generatePlan(from: onboarding(.speed, [3, 6], start: day(2025, 1, 9))))
        #expect(p.blockStartDate == nil)
        #expect(PlanMapper.blockRuns(of: p).count == p.runs.count)
        #expect(PlanMapper.planStart(of: p) == p.runs.map(\.date).min().map(monday))
    }
}

// MARK: - Recap

struct PlanRecapTests {

    @Test(arguments: [(1.0, "You nailed it."), (0.75, "Strong, steady block."), (0.5, "Solid foundation."), (0.2, "Every run counts.")])
    func recap_headlineFollowsCompletion(share: Double, headline: String) throws {
        let p = finish(try #require(PlanMapper.generatePlan(from: onboarding(.endurance, [2, 4, 6, 7]))), completing: share)
        let recap = PlanRecap.make(from: p)
        #expect(recap.headline == headline)
        #expect(recap.totalRuns == p.runs.count)
        #expect(recap.completedRuns == p.runs.filter { $0.status == .completed }.count)
    }

    @Test
    func recap_totalsAndStreaks() throws {
        let p = finish(try #require(PlanMapper.generatePlan(from: onboarding(.baseBuilder, [2, 4, 7]))), completing: 1)
        let recap = PlanRecap.make(from: p)
        let done = p.runs
        #expect(recap.weeks == PlanMapper.planLengthWeeks(for: .baseBuilder))
        #expect(recap.bestStreak == done.count)
        #expect(recap.easyShare == 1)
        #expect(recap.consistency == 1)
        #expect(recap.totalMinutes == done.reduce(0) { $0 + ($1.actual.elapsedSec ?? 0) / 60 })
        #expect(abs(recap.totalKm - done.reduce(0) { $0 + ($1.actual.distanceKm ?? 0) }) < 0.001)
        #expect((recap.growth ?? 0) > 0)
    }

    @Test
    func recap_onlyCountsTheCurrentBlock() throws {
        let first = finish(try #require(PlanMapper.generatePlan(from: onboarding(.baseBuilder, [2, 4, 7]))), completing: 1)
        let start = addDays(monday(first.runs.map(\.date).max() ?? monday1), 7)
        let next = try #require(PlanMapper.nextBlock(
            after: first, goal: .endurance, onboarding: onboarding(.endurance, [2, 4, 7]), startDate: start
        ))
        let recap = PlanRecap.make(from: next)
        #expect(recap.completedRuns == 0)
        #expect(recap.plan == .endurance)
        #expect(recap.headline == "Every run counts.")
    }

    @Test
    func planTitles_dropTheEmoji() {
        for plan in Plan.allCases {
            #expect(!plan.title.isEmpty)
            #expect(plan.title.unicodeScalars.allSatisfy { $0.isASCII })
            #expect(!plan.pitch.isEmpty)
        }
    }
}

// MARK: - Manual log / skip

struct ManualRunTests {

    @Test(arguments: [(ManualEffort.easy, 2), (.steady, 3), (.hard, 4)])
    func manualSummary_effortSetsTheZone(effort: ManualEffort, zone: Int) {
        let s = PlanSessionStore.manualSummary(
            runID: "r", durationSec: 1800, distanceKm: 5, avgHR: nil, effort: effort, maxHR: 190
        )
        #expect(s.zoneDuration[zone] == 1800)
        #expect(s.zoneDuration.values.reduce(0, +) == 1800)
        #expect(abs(s.averagePace - 6) < 0.001)   // 30 min / 5 km
        #expect(s.startDate == nil)
    }

    @Test
    func manualSummary_heartRateWinsOverEffort() {
        let s = PlanSessionStore.manualSummary(
            runID: "r", durationSec: 2400, distanceKm: 0, avgHR: 175, effort: .easy, maxHR: 190
        )
        #expect(s.zoneDuration[5] == 2400)       // 175/190 = 92%
        #expect(s.averageHeartRate == 175)
        #expect(s.averagePace == 0)              // no distance, no pace
    }

    @Test
    func manualSummary_completesTheScheduledRunOnItsDay() {
        let (store, cleanup) = isolatedStore(); defer { cleanup() }
        let runDay = day(2025, 1, 8, hour: 7)
        let r = easyRun(runDay)
        store.save(GeneratedPlan(plan: .baseBuilder, runs: [r]))
        let session = PlanSessionStore(planStore: store)

        session.apply(summary: PlanSessionStore.manualSummary(
            runID: r.id, durationSec: 1500, distanceKm: 4, avgHR: nil, effort: .easy, maxHR: 190
        ))

        let saved = session.allRuns.first
        #expect(saved?.status == .completed)
        #expect(saved?.actual.elapsedSec == 1500)
        #expect(saved?.date == runDay)
    }

    @Test
    func skipAndUndo() {
        let (store, cleanup) = isolatedStore(); defer { cleanup() }
        let now = day(2025, 1, 8, hour: 9)
        let past = easyRun(day(2025, 1, 6, hour: 7), status: .skipped)
        let today = easyRun(day(2025, 1, 8, hour: 7))
        let done = easyRun(day(2025, 1, 7, hour: 7), status: .completed)
        store.save(GeneratedPlan(plan: .baseBuilder, runs: [past, done, today]))
        let session = PlanSessionStore(planStore: store)

        session.skipRun(id: today.id)
        #expect(session.allRuns.first { $0.id == today.id }?.status == .skipped)
        session.skipRun(id: done.id)             // completed runs can't be skipped
        #expect(session.allRuns.first { $0.id == done.id }?.status == .completed)

        session.restoreRun(id: today.id, now: now)
        #expect(session.allRuns.first { $0.id == today.id }?.status == .planned)
        session.restoreRun(id: past.id, now: now) // past days stay skipped
        #expect(session.allRuns.first { $0.id == past.id }?.status == .skipped)
    }
}

// MARK: - Reminders, max HR, onboarding

struct TrainingSettingsTests {

    @Test
    func reminders_onlyFutureRunsInTheNextTwoWeeks() {
        let now = day(2025, 1, 8, hour: 9)
        let plan = GeneratedPlan(plan: .baseBuilder, runs: [
            easyRun(day(2025, 1, 8, hour: 0)),                 // today, 7:00 already passed
            easyRun(day(2025, 1, 9)),                          // tomorrow
            easyRun(day(2025, 1, 10), status: .completed),     // done
            easyRun(day(2025, 1, 12), kind: .long),
            easyRun(day(2025, 1, 30)),                         // too far
        ])
        var s = RunReminders.Settings(); s.enabled = true; s.hour = 7; s.minute = 30

        let r = RunReminders.reminders(for: plan, settings: s, now: now)
        #expect(r.map(\.fireDate) == [day(2025, 1, 9, hour: 7).addingTimeInterval(1800),
                                     day(2025, 1, 12, hour: 7).addingTimeInterval(1800)])
        #expect(r[0].body == "30 min in Zone 2. Keep it conversational.")
        #expect(r[1].body.hasSuffix("Bring water."))
        #expect(r.allSatisfy { $0.id.hasPrefix(RunReminders.idPrefix) })

        s.enabled = false
        #expect(RunReminders.reminders(for: plan, settings: s, now: now).isEmpty)
    }

    @Test
    func reminderSettings_roundTrip() {
        let name = "coursa.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        #expect(RunReminders.load(defaults: d) == RunReminders.Settings())
        let s = RunReminders.Settings(enabled: true, hour: 18, minute: 15)
        RunReminders.save(s, defaults: d)
        #expect(RunReminders.load(defaults: d) == s)
    }

    @Test(arguments: [(nil as Int?, 30, 190.0), (185, 30, 185.0), (nil, 0, 200.0), (300, 30, 190.0)])
    func maxHeartRate_overrideBeatsAge(override: Int?, age: Int, expected: Double) {
        var o = OnboardingData()
        o.personalInfo.age = age
        o.maxHROverride = override
        #expect(TRIMP.maxHeartRate(for: o) == expected)
    }

    @Test
    func onboarding_goalStepComesAfterDays() {
        let all = OnboardingStep.allCases
        #expect(all.firstIndex(of: .goal) == all.firstIndex(of: .whichDays).map { $0 + 1 })
        #expect(OnboardingStep.goal.usesProgress)
    }
}
