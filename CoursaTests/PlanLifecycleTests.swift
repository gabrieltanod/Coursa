//
//  PlanLifecycleTests.swift
//  CoursaTests
//
//  Steps 4–7: plan shape (fitness level, progression, deload, taper),
//  adaptation that compounds and never drops completed runs, the
//  user-confirmed weekly review, and Manage Plan.
//  Dates are pinned (except Manage Plan, which works from "today");
//  nothing touches the shared UserDefaults.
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

private func week(_ plan: GeneratedPlan, from start: Date) -> [ScheduledRun] {
    plan.runs.filter { $0.date >= start && $0.date < addDays(start, 7) }
}

private func minutes(_ runs: [ScheduledRun]) -> Int {
    Int((Double(runs.reduce(0) { $0 + ($1.template.targetDurationSec ?? 0) }) / 60).rounded())
}

private func isQuality(_ r: ScheduledRun) -> Bool {
    r.template.kind == .tempo || r.template.kind == .intervals
}

private func isolatedDefaults() -> UserDefaults {
    let name = "coursa.tests.\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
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
    o.personalInfo.gender = "Male"
    if let m = fiveK { o.personalBest = PersonalBest(distanceKm: 5, durationSeconds: m * 60) }
    return o
}

/// Marks every run of the week starting `start` completed at its target.
private func complete(_ plan: inout GeneratedPlan, weekOf start: Date, hr: Int = 135, fraction: Double = 1) {
    let ids = week(plan, from: start).map(\.id)
    let doneCount = max(1, Int((Double(ids.count) * fraction).rounded()))
    let done = Set(ids.suffix(doneCount))
    for i in plan.runs.indices where ids.contains(plan.runs[i].id) {
        if done.contains(plan.runs[i].id) {
            plan.runs[i].status = .completed
            plan.runs[i].actual.elapsedSec = plan.runs[i].template.targetDurationSec
            plan.runs[i].actual.avgHR = hr
        } else {
            plan.runs[i].status = .skipped
        }
    }
}

// MARK: - Plan shape

struct PlanShapeTests {

    @Test(arguments: [
        (nil as Int?, 0.0, PlanMapper.FitnessLevel.beginner),
        (40 * 60, 5.0, .beginner),          // 40:00 5K
        (30 * 60, 5.0, .intermediate),      // 30:00 5K
        (60 * 60, 10.0, .intermediate),     // 60:00 10K ≈ 28:47 5K
        (22 * 60, 5.0, .advanced),          // 22:00 5K
        (105 * 60, 21.1, .advanced),        // 1:45 half ≈ 23:07 5K
    ])
    func fitnessLevel_fromPersonalBest(seconds: Int?, km: Double, expected: PlanMapper.FitnessLevel) {
        let pb = PersonalBest(distanceKm: km, durationSeconds: seconds ?? 0)
        #expect(PlanMapper.FitnessLevel(personalBest: pb) == expected)
    }

    @Test(arguments: [(nil as Int?, 30), (30, 40), (22, 50)])
    func weekOneVolume_followsFitnessLevel(fiveK: Int?, sessionMinutes: Int) throws {
        let days: Set<Int> = [2, 4, 6]
        let plan = try #require(PlanMapper.generatePlan(from: onboarding(.baseBuilder, days, fiveK: fiveK)))
        #expect(plan.weeklyTargetMinutes?.first == 3 * sessionMinutes)
        #expect(abs(minutes(week(plan, from: monday1)) - 3 * sessionMinutes) <= 3)
    }

    @Test
    func curve_buildsDeloadsAndReturns() {
        let c = PlanMapper.weeklyMinutesCurve(start: 100, weeks: 8, plan: .endurance)
        #expect(c == [100, 105, 110, 88, 110, 116, 122, 97])
    }

    @Test
    func curve_halfMarathon_tapersAndSkipsLateDeload() {
        let c = PlanMapper.weeklyMinutesCurve(start: 100, weeks: 10, plan: .halfMarathonPrep)
        // deload only in week 4; weeks 7–8 build; 9–10 taper (80%, 60% of peak)
        #expect(c == [100, 105, 110, 88, 110, 116, 122, 128, 102, 77])
        #expect(PlanMapper.weekKind(8, plan: .halfMarathonPrep, totalWeeks: 10) == .build)
        #expect(PlanMapper.weekKind(10, plan: .halfMarathonPrep, totalWeeks: 10) == .taper(0.6))
    }

    @Test(arguments: [Set([2, 4, 6]), Set([2, 3, 5, 7, 1]), Set([3, 5, 7, 1])])
    func qualitySessions_stayAwayFromLongRun(days: Set<Int>) {
        let runs = WeeklyPlanner.week(
            plan: .halfMarathonPrep, weekStart: monday1, weekKind: .build, weekNumber: 1,
            selectedDays: days, totalMinutes: 240
        )
        let long = runs.last!
        #expect(long.template.kind == .long)
        let hard = runs.filter(isQuality)
        #expect(!hard.isEmpty)
        let idx = { (r: ScheduledRun) in WeeklyPlanner.mondayFirstIndex(cal.component(.weekday, from: r.date)) }
        for q in hard {
            #expect(WeeklyPlanner.circularDistance(idx(q), idx(long)) >= 2, "quality next to the long run")
        }
        if hard.count == 2 {
            #expect(WeeklyPlanner.circularDistance(idx(hard[0]), idx(hard[1])) >= 2, "back-to-back quality")
        }
        #expect(Double(minutes(hard)) <= 240 * 0.2 + 1)
    }

    @Test
    func smallWeek_dropsQualityThatWouldBeTooShort() {
        // 3 × 20 min speed week: 20% = 12 min < 15 min minimum → all easy
        let runs = WeeklyPlanner.week(
            plan: .speed, weekStart: monday1, weekKind: .build, weekNumber: 1,
            selectedDays: [2, 4, 6], totalMinutes: 60
        )
        #expect(!runs.contains(where: isQuality))
        #expect(minutes(runs) == 60)
    }
}

// MARK: - Adaptation

struct PlanAdaptationLifecycleTests {

    let speedDays: Set<Int> = [2, 4, 6, 7]  // Mon Wed Fri Sat

    @Test
    func adaptation_compoundsThroughLaterWeeks() throws {
        var plan = try #require(PlanMapper.generatePlan(from: onboarding(.endurance, [2, 4, 6])))
        let before = try #require(plan.weeklyTargetMinutes)
        complete(&plan, weekOf: monday1, fraction: 0.34)  // 1 of 3 runs → no growth

        let adapted = PlanMapper.applyWeeklyAdaptation(
            existing: plan, closingWeekStart: monday1, selectedDays: [2, 4, 6],
            onboarding: onboarding(.endurance, [2, 4, 6]), now: day(2025, 1, 12, hour: 20)
        )
        let after = try #require(adapted.weeklyTargetMinutes)
        #expect(after[0] == before[0])
        #expect(after[1] == before[0], "week 2 repeats week 1")
        // every later week moved by the same factor (no growth carried in)
        let factor = Double(before[0]) / Double(before[1])
        for k in 2..<before.count {
            #expect(abs(Double(after[k]) - Double(before[k]) * factor) <= 1, "week \(k + 1)")
        }
        // and the runs follow the new targets
        let w3 = week(adapted, from: addDays(monday1, 14))
        #expect(abs(minutes(w3) - after[2]) <= 3)
    }

    @Test
    func adaptation_keepsCompletedRunsAndStableIDs() throws {
        var plan = try #require(PlanMapper.generatePlan(from: onboarding(.endurance, [2, 4, 6])))
        complete(&plan, weekOf: monday1)
        // Week 2 Monday already done before the review is confirmed
        let week2Monday = addDays(monday1, 7)
        let mondayIdx = try #require(plan.runs.firstIndex { cal.isDate($0.date, inSameDayAs: week2Monday) })
        plan.runs[mondayIdx].status = .completed
        plan.runs[mondayIdx].actual.elapsedSec = 1800
        let doneRun = plan.runs[mondayIdx]
        let plannedIDs = Dictionary(uniqueKeysWithValues: week(plan, from: week2Monday)
            .filter { $0.status == .planned }.map { (cal.startOfDay(for: $0.date), $0.id) })

        let adapted = PlanMapper.applyWeeklyAdaptation(
            existing: plan, closingWeekStart: monday1, selectedDays: [2, 4, 6],
            onboarding: onboarding(.endurance, [2, 4, 6]), now: day(2025, 1, 13, hour: 19)
        )
        #expect(adapted.runs.contains(doneRun), "completed run untouched")
        let sameDay = adapted.runs.filter { cal.isDate($0.date, inSameDayAs: week2Monday) }
        #expect(sameDay.count == 1, "no new run on a day that already has one")
        for r in week(adapted, from: week2Monday) where r.status == .planned {
            #expect(plannedIDs[cal.startOfDay(for: r.date)] == r.id, "replaced run keeps its id")
        }
        // all of week 1 kept as is
        #expect(week(adapted, from: monday1) == week(plan, from: monday1))
    }

    @Test(arguments: [Plan.speed, Plan.halfMarathonPrep])
    func adaptation_keepsTempoAndIntervals(goal: Plan) throws {
        var plan = try #require(PlanMapper.generatePlan(from: onboarding(goal, speedDays)))
        complete(&plan, weekOf: monday1)
        let adapted = PlanMapper.applyWeeklyAdaptation(
            existing: plan, closingWeekStart: monday1, selectedDays: speedDays,
            onboarding: onboarding(goal, speedDays), now: day(2025, 1, 12, hour: 20)
        )
        #expect(adapted.plan == goal)
        let w2 = week(adapted, from: addDays(monday1, 7))
        #expect(w2.contains(where: isQuality), "\(goal) week 2 keeps quality work")
        #expect(adapted.runs.last.map { $0.date < addDays(monday1, 7 * PlanMapper.planLengthWeeks(for: goal)) } == true,
                "nothing beyond the plan's length")
    }

    @Test
    func adaptation_afterLastWeek_changesNothing() throws {
        var plan = try #require(PlanMapper.generatePlan(from: onboarding(.baseBuilder, [2, 4, 6])))
        let lastWeek = addDays(monday1, 7 * 7)
        complete(&plan, weekOf: lastWeek)
        let adapted = PlanMapper.applyWeeklyAdaptation(
            existing: plan, closingWeekStart: lastWeek, selectedDays: [2, 4, 6],
            onboarding: nil, now: addDays(lastWeek, 6)
        )
        #expect(adapted == plan)
    }

    @Test
    func reviewRecommendation_matchesWhatAdjustApplies() throws {
        var plan = try #require(PlanMapper.generatePlan(from: onboarding(.endurance, [2, 4, 6])))
        complete(&plan, weekOf: monday1)
        let ob = onboarding(.endurance, [2, 4, 6])
        let perf = PlanAdaptationHelper.calculatePerformanceMetrics(for: monday1, plan: plan, onboarding: ob)
        let adapted = AdaptationCoordinator.applyAdjustment(plan: plan, weekStart: monday1, onboarding: ob,
                                                            now: day(2025, 1, 12, hour: 20))
        #expect(perf.recommendedNextWeekMinutes == adapted.weeklyTargetMinutes?[1])
    }
}

// MARK: - User-confirmed weekly review

struct WeeklyReviewTests {

    private func plan() throws -> GeneratedPlan {
        try #require(PlanMapper.generatePlan(from: onboarding(.baseBuilder, [2, 4, 6])))
    }

    @Test
    func currentWeek_readyTwoHoursAfterLastRun() throws {
        var p = try plan()
        complete(&p, weekOf: monday1)
        let defaults = isolatedDefaults()
        let friday = day(2025, 1, 10)  // last run's date (midnight)
        #expect(AdaptationCoordinator.pendingReviewWeek(plan: p, now: friday.addingTimeInterval(3600), defaults: defaults) == nil)
        #expect(AdaptationCoordinator.pendingReviewWeek(plan: p, now: friday.addingTimeInterval(3 * 3600), defaults: defaults) == monday1)
    }

    @Test
    func previousWeek_readyEvenWhenLastRunWasSkipped() throws {
        var p = try plan()
        complete(&p, weekOf: monday1, fraction: 0.34)
        let lastIdx = try #require(p.runs.lastIndex { $0.date < addDays(monday1, 7) })
        p.runs[lastIdx].status = .skipped
        let defaults = isolatedDefaults()
        #expect(AdaptationCoordinator.pendingReviewWeek(plan: p, now: day(2025, 1, 11), defaults: defaults) == nil,
                "week not over, last run not completed")
        #expect(AdaptationCoordinator.pendingReviewWeek(plan: p, now: day(2025, 1, 14, hour: 9), defaults: defaults) == monday1)
    }

    @Test
    func reviewedWeek_isNotOfferedAgain() throws {
        var p = try plan()
        complete(&p, weekOf: monday1)
        let defaults = isolatedDefaults()
        let now = day(2025, 1, 11, hour: 9)
        #expect(AdaptationCoordinator.pendingReviewWeek(plan: p, now: now, defaults: defaults) == monday1)
        AdaptationCoordinator.markReviewed(weekStart: monday1, defaults: defaults)
        #expect(AdaptationCoordinator.pendingReviewWeek(plan: p, now: now, defaults: defaults) == nil)
        #expect(AdaptationCoordinator.pendingReviewWeek(plan: p, now: day(2025, 1, 14), defaults: defaults) == nil)
    }

    @Test
    func lastPlanWeek_hasNothingToReview() throws {
        var p = try plan()
        let lastWeek = addDays(monday1, 7 * 7)
        complete(&p, weekOf: lastWeek)
        let defaults = isolatedDefaults()
        AdaptationCoordinator.markReviewed(weekStart: addDays(lastWeek, -7), defaults: defaults)
        #expect(AdaptationCoordinator.pendingReviewWeek(plan: p, now: addDays(lastWeek, 6), defaults: defaults) == nil)
    }

    @Test
    func selectedDays_fallBackToThePlan() throws {
        let p = try plan()
        #expect(AdaptationCoordinator.selectedDays(onboarding: nil, plan: p, now: monday1) == [2, 4, 6])
        var o = OnboardingData()
        o.trainingPrefs.selectedDays = [3, 5]
        #expect(AdaptationCoordinator.selectedDays(onboarding: o, plan: p, now: monday1) == [3, 5])
    }
}

// MARK: - Manage Plan

struct ManagePlanTests {

    private final class Box { var onboarding: OnboardingData? }

    /// Plan that started two Mondays ago, with today's run completed.
    private func setup() throws -> (UserDefaultsPlanStore, Box, ScheduledRun) {
        let today = cal.startOfDay(for: Date())
        let weekday = cal.component(.weekday, from: today)
        let thisMonday = addDays(today, -WeeklyPlanner.mondayFirstIndex(weekday))
        // train on today's weekday plus two others
        let days = Set([0, 2, 4].map { (weekday - 1 + $0) % 7 + 1 })
        var o = onboarding(.halfMarathonPrep, days, start: addDays(thisMonday, -14))
        o.trainingPrefs.daysPerWeek = days.count
        var plan = try #require(PlanMapper.generatePlan(from: o))
        let todayIdx = try #require(plan.runs.firstIndex { cal.isDate($0.date, inSameDayAs: today) })
        plan.runs[todayIdx].status = .completed
        plan.runs[todayIdx].actual.elapsedSec = 1500

        let store = UserDefaultsPlanStore(defaults: isolatedDefaults())
        store.save(plan)
        let box = Box()
        box.onboarding = o
        return (store, box, plan.runs[todayIdx])
    }

    @Test
    func save_keepsTodaysCompletedRun_andPersistsDaysAndPlan() throws {
        let (store, box, doneToday) = try setup()
        let vm = ManagePlanViewModel(
            store: store,
            loadOnboarding: { box.onboarding },
            saveOnboarding: { box.onboarding = $0 }
        )
        #expect(vm.selectedDays == box.onboarding?.trainingPrefs.selectedDays)
        #expect(!vm.hasChanges)

        let newDays: Set<Int> = [2, 4, 6, 1]
        vm.selectedDays = newDays
        #expect(vm.hasChanges)
        vm.saveChanges()

        let saved = try #require(store.load())
        #expect(saved.plan == .halfMarathonPrep, "chosen plan kept")
        #expect(saved.runs.contains(doneToday), "today's completed run kept")
        #expect(box.onboarding?.trainingPrefs.selectedDays == newDays)
        #expect(box.onboarding?.trainingPrefs.daysPerWeek == 4)
        #expect(box.onboarding?.selectedPlan == .halfMarathonPrep)
        let tomorrow = addDays(cal.startOfDay(for: Date()), 1)
        #expect(saved.runs.filter { $0.date >= tomorrow }.allSatisfy { newDays.contains(cal.component(.weekday, from: $0.date)) })
        #expect(saved.runs.filter { $0.date >= tomorrow }.contains(where: isQuality), "HM keeps quality after a schedule change")
        #expect(!vm.hasChanges, "saved state is the new baseline")
    }

    @Test
    func missingPlan_doesNotCrash_andSaveGeneratesOne() throws {
        let store = UserDefaultsPlanStore(defaults: isolatedDefaults())
        let box = Box()
        box.onboarding = onboarding(.speed, [2, 4, 6])
        let vm = ManagePlanViewModel(store: store, loadOnboarding: { box.onboarding }, saveOnboarding: { box.onboarding = $0 })
        #expect(vm.plan == .speed)
        vm.selectedDays = [3, 5, 7]
        vm.saveChanges()
        let saved = try #require(store.load())
        #expect(saved.plan == .speed)
        #expect(saved.runs.allSatisfy { [3, 5, 7].contains(cal.component(.weekday, from: $0.date)) })
        #expect(saved.runs.allSatisfy { $0.date >= cal.startOfDay(for: Date()) })
    }
}
