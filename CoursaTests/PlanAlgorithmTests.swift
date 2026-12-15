//
//  PlanAlgorithmTests.swift
//  CoursaTests
//
//  Step 3: plan generation + weekly adaptation behave sanely across fitness
//  levels (2 / 3 / 5 days, low / mid / high volume) and goals (all 4 plans).
//  All dates are pinned; nothing reads UserDefaults (onboarding is passed in).
//

import Foundation
import Testing

@testable import Coursa

// MARK: - Shared fixtures

private let cal = Calendar.current

private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 0) -> Date {
    var c = DateComponents()
    c.year = y; c.month = m; c.day = d; c.hour = hour
    return cal.date(from: c)!
}

private func weekday(_ d: Date) -> Int { cal.component(.weekday, from: d) }

private func minutes(_ runs: [ScheduledRun]) -> Int {
    let sec = runs.reduce(0) { $0 + ($1.template.targetDurationSec ?? 0) }
    return Int((Double(sec) / 60).rounded())
}

private func runs(_ plan: GeneratedPlan, week start: Date) -> [ScheduledRun] {
    let end = cal.date(byAdding: .day, value: 7, to: start)!
    return plan.runs.filter { $0.date >= start && $0.date < end }
}

/// Weekday ints: Sun=1 … Sat=7
enum TrainingDays {
    static let beginner: Set<Int> = [3, 7]                 // Tue, Sat
    static let intermediate: Set<Int> = [2, 4, 6]          // Mon, Wed, Fri
    static let advanced: Set<Int> = [2, 3, 5, 7, 1]        // Mon, Tue, Thu, Sat, Sun
}

struct TrainingProfile: CustomTestStringConvertible {
    let name: String
    let days: Set<Int>
    /// Expected week-1 minutes (days × session length for the fitness level).
    let startMinutes: Int
    let avgHR: Int
    let age: Int
    let gender: String
    /// Onboarding personal best (5K, minutes); nil = none → beginner volume.
    var fiveKMinutes: Int? = nil
    var testDescription: String { name }

    var onboarding: OnboardingData {
        var o = OnboardingData()
        o.personalInfo.age = age
        o.personalInfo.gender = gender
        o.trainingPrefs.selectedDays = days
        o.trainingPrefs.daysPerWeek = days.count
        if let m = fiveKMinutes {
            o.personalBest = PersonalBest(distanceKm: 5, durationSeconds: m * 60)
        }
        return o
    }
}

let trainingProfiles: [TrainingProfile] = [
    TrainingProfile(name: "beginner 2d, no PB", days: TrainingDays.beginner, startMinutes: 60, avgHR: 128, age: 45, gender: "Female"),
    TrainingProfile(name: "intermediate 3d, 5K 30:00", days: TrainingDays.intermediate, startMinutes: 120, avgHR: 135, age: 30, gender: "Male", fiveKMinutes: 30),
    TrainingProfile(name: "advanced 5d, 5K 22:00", days: TrainingDays.advanced, startMinutes: 250, avgHR: 142, age: 25, gender: "Male", fiveKMinutes: 22),
]

// MARK: - Initial generation (all goals × fitness levels)

struct PlanGenerationTests {

    /// Thursday, so a Monday-floored plan would land runs in the past.
    let start = date(2025, 1, 9, hour: 15)

    private func onboarding(_ plan: Plan, _ days: Set<Int>) -> OnboardingData {
        var o = OnboardingData()
        o.selectedPlan = plan
        o.trainingPrefs.selectedDays = days
        o.trainingPrefs.daysPerWeek = days.count
        o.startDate = start
        return o
    }

    @Test(arguments: Plan.allCases, [TrainingDays.beginner, TrainingDays.intermediate, TrainingDays.advanced])
    func generatedPlan_isWellFormed(plan: Plan, days: Set<Int>) throws {
        let generated = try #require(PlanMapper.generatePlan(from: onboarding(plan, days)))
        let weeks = plan == .halfMarathonPrep ? 10 : 8

        #expect(generated.plan == plan)
        // Every week has one run per selected day, except week 1, which
        // starts on Thursday (Mon–Wed of that week are before the start).
        let droppedInWeek1 = days.filter { WeeklyPlanner.mondayFirstIndex($0) < 3 }.count
        #expect(generated.runs.count == days.count * weeks - droppedInWeek1)
        #expect(generated.runs.allSatisfy { $0.date >= cal.startOfDay(for: start) },
                "no run before the chosen start date")
        #expect(generated.runs.allSatisfy { days.contains(weekday($0.date)) },
                "runs only on selected days")
        #expect(generated.runs == generated.runs.sorted { $0.date < $1.date })
        #expect(generated.weeklyTargetMinutes?.count == weeks)

        // Weeks 2…N: planned minutes match the stored target, long run last,
        // tempo/intervals only for Speed / Half Marathon, ≤ 20% of the week.
        let targets = try #require(generated.weeklyTargetMinutes)
        let monday1 = date(2025, 1, 6)
        for w in 2...weeks {
            let start = cal.date(byAdding: .day, value: 7 * (w - 1), to: monday1)!
            let week = runs(generated, week: start)
            #expect(week.count == days.count)
            #expect(abs(minutes(week) - targets[w - 1]) <= days.count, "week \(w) minutes")
            #expect(week.last?.template.kind == .long, "week \(w): long run last")
            let quality = week.filter { $0.template.kind == .tempo || $0.template.kind == .intervals }
            if plan == .baseBuilder || plan == .endurance {
                #expect(quality.isEmpty, "\(plan) stays Zone 2")
            }
            #expect(Double(minutes(quality)) <= Double(minutes(week)) * 0.2 + 1, "80/20 in week \(w)")
            if PlanMapper.weekKind(w, plan: plan, totalWeeks: weeks) == .deload {
                #expect(quality.isEmpty, "deload week \(w) is all easy")
            }
        }
    }

    @Test(arguments: [Plan.speed, Plan.halfMarathonPrep])
    func qualityGoals_getTempoAndIntervals(plan: Plan) throws {
        let generated = try #require(PlanMapper.generatePlan(from: onboarding(plan, TrainingDays.advanced)))
        let kinds = Set(generated.runs.map(\.template.kind))
        #expect(kinds.contains(.tempo))
        #expect(kinds.contains(.intervals))
    }

    @Test
    func startWeekWithNoDaysLeft_startsNextMonday() throws {
        var o = onboarding(.baseBuilder, [2, 3])  // Mon, Tue; start is Thursday
        o.startDate = start
        let generated = try #require(PlanMapper.generatePlan(from: o))
        #expect(generated.runs.count == 2 * 8, "full 8 weeks from next Monday")
        #expect(generated.runs.first?.date == date(2025, 1, 13))
    }

    @Test
    func regenerate_keepsTenWeekHalfMarathonLength() throws {
        let original = try #require(PlanMapper.generatePlan(from: onboarding(.halfMarathonPrep, TrainingDays.intermediate)))
        let originalLastWeek = try #require(original.runs.last).date

        // Change schedule two weeks in
        let today = cal.date(byAdding: .day, value: 14, to: start)!
        let regenerated = PlanMapper.regeneratePlan(
            existing: original, newSelectedDays: [3, 5, 7], today: today
        )
        let newLast = try #require(regenerated.runs.last).date
        let gapDays = cal.dateComponents([.day], from: newLast, to: originalLastWeek).day ?? 99
        #expect(abs(gapDays) < 7, "regenerated plan must end in the same week as the original")
    }
}

// MARK: - WeeklyPlanner

struct WeeklyPlannerTests {

    let monday = date(2025, 1, 6)

    @Test(arguments: [
        Set([2, 4, 6]),        // Mon Wed Fri
        Set([1, 3, 5]),        // Sun Tue Thu: Sunday must sort LAST
        Set([7, 1]),           // Sat Sun
        TrainingDays.advanced,
        Set(1...7),
    ])
    func longRun_isLastSessionOfWeek(days: Set<Int>) {
        let week = WeeklyPlanner.zone2Week(
            weekStart: monday, selectedDays: days, frequency: days.count, totalZ2Minutes: 180
        )
        #expect(week.count == days.count)
        #expect(week.last?.template.kind == .long)
        #expect(week.filter { $0.template.kind == .long }.count == 1)
        #expect(week.allSatisfy { $0.date >= monday && $0.date < cal.date(byAdding: .day, value: 7, to: monday)! })
    }

    @Test(arguments: [(TrainingDays.beginner, 60), (TrainingDays.intermediate, 150), (TrainingDays.advanced, 300)])
    func totalMinutes_matchTarget(days: Set<Int>, target: Int) {
        let week = WeeklyPlanner.zone2Week(
            weekStart: monday, selectedDays: days, frequency: days.count, totalZ2Minutes: target
        )
        #expect(minutes(week) == target)
        #expect(week.allSatisfy { $0.template.targetHRZone == .z2 })
    }
}

// MARK: - AdaptationEngine rules

struct AdaptationEngineRuleTests {

    private func next(
        base: Int, last: Double = 100, this: Double,
        completion: Double? = nil, reference: Int? = nil, deload: Bool = false
    ) -> Int {
        AdaptationEngine.nextWeekMinutes(
            lastWeekTRIMP: last, thisWeekTRIMP: this, lastWeekMinutes: base,
            runningFrequency: 3, completionRatio: completion,
            referenceMinutes: reference, isDeloadWeek: deload
        )
    }

    @Test(arguments: [40, 60, 100, 150, 300])
    func goodWeek_growsAboutFivePercent_neverPastTenPercent(base: Int) {
        let n = next(base: base, this: 105)
        #expect(n > base)
        #expect(Double(n) <= Double(base) * 1.10)
    }

    @Test
    func lowVolumeRunner_isNotForcedUpTo150() {
        // Old floor: 100 min → 150 (+50%), 60 min → 150 (+150%).
        #expect(next(base: 60, this: 105) == 63)
        #expect(next(base: 100, this: 80) == 100)
    }

    @Test
    func lowCompletion_blocksProgression() {
        #expect(next(base: 150, this: 105, completion: 0.6) == 150)
        #expect(next(base: 150, this: 105, completion: 0.85) == 158)
    }

    @Test
    func overreach_isCappedAtTenPercentOverReference() {
        // Base 180 after a big overshoot; previous week was 120.
        #expect(next(base: 180, this: 150, reference: 120) == 132)
        // Without a reference it repeats (PRD).
        #expect(next(base: 180, this: 150) == 180)
    }

    @Test
    func deloadWeek_dropsTwentyPercent() {
        #expect(next(base: 200, this: 105, deload: true) == 160)
    }

    @Test
    func noReference_repeats() {
        #expect(next(base: 150, last: 0, this: 100) == 150)
    }
}

// MARK: - Multi-week simulation through PlanMapper

struct AdaptationSimulationTests {

    let week1 = date(2025, 1, 6)  // Monday

    private func weekStart(_ n: Int) -> Date {
        cal.date(byAdding: .day, value: 7 * (n - 1), to: week1)!
    }

    /// Generates the real plan (starting Monday), then each week completes
    /// `fraction` of its runs (always the last one), skips the rest and
    /// confirms the weekly review the next Monday. Returns planned minutes
    /// per week as the runner saw them.
    private func simulate(_ p: TrainingProfile, plan goal: Plan = .baseBuilder, fraction: Double = 1.0) throws -> [Int] {
        var o = p.onboarding
        o.selectedPlan = goal
        o.startDate = week1
        var plan = try #require(PlanMapper.generatePlan(from: o))
        let weeks = PlanMapper.planLengthWeeks(for: goal)
        var volumes: [Int] = []
        for n in 1...weeks {
            let start = weekStart(n)
            let weekRuns = runs(plan, week: start)
            volumes.append(minutes(weekRuns))
            let doneCount = max(1, Int((Double(weekRuns.count) * fraction).rounded()))
            let doneIDs = Set(weekRuns.suffix(doneCount).map(\.id))
            for i in plan.runs.indices where doneIDs.contains(plan.runs[i].id) {
                plan.runs[i].status = .completed
                plan.runs[i].actual.elapsedSec = plan.runs[i].template.targetDurationSec
                plan.runs[i].actual.avgHR = p.avgHR
            }
            for i in plan.runs.indices
            where !doneIDs.contains(plan.runs[i].id) && weekRuns.contains(where: { $0.id == plan.runs[i].id }) {
                plan.runs[i].status = .skipped
            }
            let monday8am = cal.date(byAdding: .hour, value: 8, to: weekStart(n + 1))!
            plan = PlanMapper.applyWeeklyAdaptationIfDue(
                existing: plan, selectedDays: p.days, now: monday8am, onboarding: p.onboarding
            )
        }
        return volumes
    }

    @Test(arguments: trainingProfiles)
    func fullCompliance_progressesWithinTenPercent_andDeloadsEveryFourthWeek(_ p: TrainingProfile) throws {
        let v = try simulate(p)  // weeks 1…8
        #expect(v.count == 8)

        for n in 2...8 where !PlanMapper.isDeloadWeek(n) {
            // compare with the previous NON-deload week
            let prev = PlanMapper.isDeloadWeek(n - 1) ? v[n - 3] : v[n - 2]
            #expect(Double(v[n - 1]) <= Double(prev) * 1.10 + 1,
                    "\(p.name) week \(n): \(v[n - 1]) vs \(prev) — over +10%")
            #expect(v[n - 1] >= prev, "\(p.name) week \(n) should not shrink")
        }
        // Deload weeks 4 and 8 ≈ 80% of the week before
        for d in [4, 8] {
            let ratio = Double(v[d - 1]) / Double(v[d - 2])
            #expect(ratio > 0.75 && ratio < 0.85, "\(p.name) week \(d) deload ratio \(ratio)")
        }
        // After deload, back to the pre-deload level
        #expect(abs(v[4] - v[2]) <= p.days.count, "\(p.name) week 5 returns to week 3 volume")
        // Over two months the plan actually grew
        #expect(v[6] > v[0], "\(p.name) volumes \(v)")
    }

    @Test(arguments: trainingProfiles)
    func halfMarathon_fullCompliance_tapersInTheLastTwoWeeks(_ p: TrainingProfile) throws {
        let v = try simulate(p, plan: .halfMarathonPrep)  // weeks 1…10
        #expect(v.count == 10)
        let peak = Double(v[0..<8].max() ?? 0)
        let taper1 = Double(v[8]) / peak, taper2 = Double(v[9]) / peak
        #expect(taper1 > 0.72 && taper1 < 0.88, "\(p.name) week 9 taper \(taper1), volumes \(v)")
        #expect(taper2 > 0.52 && taper2 < 0.68, "\(p.name) week 10 taper \(taper2), volumes \(v)")
        #expect(v[7] >= v[6], "\(p.name): no deload right before the taper")
    }

    @Test(arguments: trainingProfiles)
    func skippingHalfTheRuns_neverIncreasesVolume(_ p: TrainingProfile) throws {
        // Old behaviour counted skipped runs at full duration, so this grew.
        let v = try simulate(p, fraction: 0.5)
        for n in 2...6 where !PlanMapper.isDeloadWeek(n) && !PlanMapper.isDeloadWeek(n - 1) {
            #expect(v[n - 1] <= v[n - 2], "\(p.name) volumes \(v)")
        }
    }
}
