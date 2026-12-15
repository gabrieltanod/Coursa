//
//  PlanMapper.swift
//  Coursa
//
//  Created by Gabriel Tanod on 24/10/25.
//
//  Summary
//  -------
//  PlanMapper converts plan intent (selected goal, start date, chosen days)
//  into concrete, chronological runs, and keeps the future part of a plan in
//  step with the runner (weekly adaptation, schedule changes).
//  Weeks are Monday-based; week 1 is the week of the plan's first run.
//
//  Responsibilities
//  ----------------
//  - Initial generation: starting volume from the runner's fitness level
//    (personal best), weekly progression, a deload every 4th week and a taper
//    for Half Marathon. Sessions follow the goal (WeeklyPlanner.week).
//  - "Preserve the past" rule: completed/skipped/past sessions are never
//    removed or changed.
//  - Weekly adaptation (user-confirmed): next week's minutes from the closing
//    week's load (+10% cap); the change carries through every later week.
//  - Schedule change (Manage Plan): rebuild the future on the new days.
//

import Foundation
import SwiftUI

// MARK: - Public API

enum PlanMapper {

    // === Onboarding ===
    static func generatePlan(from data: OnboardingData) -> GeneratedPlan? {
        guard
            let selectedPlan = data.selectedPlan ?? data.recommendedPlan,
            !data.trainingPrefs.selectedDays.isEmpty
        else { return nil }

        let days = data.trainingPrefs.selectedDays
        let level = FitnessLevel(personalBest: data.personalBest)
        // New users have no run history yet, so this is the 7:30/km fallback;
        // distances are re-estimated as real runs come in.
        let block = buildBlock(
            plan: selectedPlan, days: days, startMinutes: days.count * level.sessionMinutes,
            startDate: data.startDate, pace: PaceRecommendationHelper.fallbackPaceSecondsPerKm
        )
        return GeneratedPlan(plan: selectedPlan, runs: block.runs, weeklyTargetMinutes: block.targets)
    }

    /// One training block: weekly targets from `startMinutes`, built week by
    /// week from the week of `startDate`. Runs before the start day are
    /// dropped; if the start week has no selected day left, the block
    /// starts next Monday.
    static func buildBlock(
        plan: Plan, days: Set<Int>, startMinutes: Int, startDate: Date, pace: Double?
    ) -> (runs: [ScheduledRun], targets: [Int], planStart: Date) {
        let totalWeeks = planLengthWeeks(for: plan)
        let targets = weeklyMinutesCurve(start: startMinutes, weeks: totalWeeks, plan: plan)
        let start = Calendar.current.startOfDay(for: startDate)
        var planStart = start.mondayFloor()
        if buildWeek(plan: plan, weekNumber: 1, totalWeeks: totalWeeks, planStart: planStart,
                     selectedDays: days, minutes: targets[0], pace: pace)
            .allSatisfy({ $0.date < start }) {
            planStart = planStart.addingWeeks(1)
        }

        var runs: [ScheduledRun] = []
        for w in 1...totalWeeks {
            runs += buildWeek(plan: plan, weekNumber: w, totalWeeks: totalWeeks, planStart: planStart,
                              selectedDays: days, minutes: targets[w - 1], pace: pace)
                .filter { $0.date >= start }
        }
        return (runs, targets, planStart)
    }

    // === Next block (after a plan is finished) ===

    /// A new block for `goal` that starts from what the runner actually
    /// reached: 90% of their best completed week in the last 4 weeks of the
    /// block (falls back to the personal-best level). Earlier runs stay as
    /// history; unfinished planned runs from the start day on are dropped.
    static func nextBlock(
        after existing: GeneratedPlan, goal: Plan, onboarding: OnboardingData, startDate: Date
    ) -> GeneratedPlan? {
        let days = onboarding.trainingPrefs.selectedDays.isEmpty
            ? inferSelectedDays(from: existing, now: startDate)
            : onboarding.trainingPrefs.selectedDays
        guard !days.isEmpty else { return nil }
        let fallback = days.count * FitnessLevel(personalBest: onboarding.personalBest).sessionMinutes
        let startMinutes = nextBlockStartMinutes(after: existing, days: days.count, fallback: fallback)
        let block = buildBlock(
            plan: goal, days: days, startMinutes: startMinutes, startDate: startDate,
            pace: PaceRecommendationHelper.recommendedPaceSecondsPerKm(plan: existing)
        )
        let firstNewDay = Calendar.current.startOfDay(for: startDate)
        let history = existing.runs.filter { $0.date < firstNewDay || $0.status != .planned }
        return GeneratedPlan(
            plan: goal,
            runs: (history + block.runs).sorted { $0.date < $1.date },
            weeklyTargetMinutes: block.targets,
            blockStartDate: block.planStart
        )
    }

    static func nextBlockStartMinutes(after plan: GeneratedPlan, days: Int, fallback: Int) -> Int {
        let runs = blockRuns(of: plan)
        guard let last = runs.map(\.date).max()?.mondayFloor() else { return fallback }
        let best = (0..<4).map { back -> Int in
            let week = runs.filter {
                $0.status == .completed && $0.date >= last.addingWeeks(-back) && $0.date < last.addingWeeks(1 - back)
            }
            return WeeklyPlanner.estimatedWeeklyMinutes(from: week)
        }.max() ?? 0
        guard best > 0 else { return fallback }
        return max(days * 20, Int((Double(best) * 0.9).rounded()))
    }

    /// Runs of the current block (everything for a first block).
    static func blockRuns(of plan: GeneratedPlan) -> [ScheduledRun] {
        guard let start = plan.blockStartDate?.mondayFloor() else { return plan.runs }
        return plan.runs.filter { $0.date >= start }
    }

    /// The block is done once nothing is left to run: every run is
    /// completed/skipped, or its last run day is over.
    static func isBlockComplete(_ plan: GeneratedPlan, now: Date = Date()) -> Bool {
        let runs = blockRuns(of: plan)
        guard let lastDay = runs.map(\.date).max() else { return false }
        if runs.allSatisfy({ $0.status != .planned }) { return true }
        return Calendar.current.startOfDay(for: now) > Calendar.current.startOfDay(for: lastDay)
    }

    /// Monday of week 1 of the current block.
    static func planStart(of plan: GeneratedPlan) -> Date? {
        if let start = plan.blockStartDate { return start.mondayFloor() }
        return plan.runs.map(\.date).min()?.mondayFloor()
    }

    // === Manage Plan / schedule change (preserve past) ===
    static func regeneratePlan(
        existing: GeneratedPlan,
        newPlan: Plan? = nil,
        newSelectedDays: Set<Int>,
        today: Date = Date()
    ) -> GeneratedPlan {
        let todayStart = Calendar.current.startOfDay(for: today)
        let plan = newPlan ?? existing.plan
        guard let planStart = planStart(of: existing) else {
            return existing
        }
        let targets = weeklyTargets(of: existing)
        let pace = PaceRecommendationHelper.recommendedPaceSecondsPerKm(plan: existing)

        // Rebuild every week from the current one to the end of the plan.
        let fromWeek = max(1, planWeekNumber(of: todayStart.mondayFloor(), planStart: planStart))
        let rebuilt = rebuild(
            existing: existing, plan: plan, planStart: planStart, fromWeek: fromWeek,
            targets: targets, selectedDays: newSelectedDays, today: todayStart, pace: pace
        )
        return GeneratedPlan(plan: plan, runs: rebuilt, weeklyTargetMinutes: targets,
                             blockStartDate: existing.blockStartDate)
    }

    // === Weekly adaptation application ===

    /// Adapts the plan after the week that started `closingWeekStart`. The
    /// following week's minutes come from that week's load; every later week
    /// moves by the same factor, so the change compounds. Completed, skipped
    /// and past runs are kept; planned runs from today on are rebuilt for the
    /// plan's goal (Speed / Half Marathon keep tempo and intervals).
    static func applyWeeklyAdaptation(
        existing: GeneratedPlan,
        closingWeekStart rawClosingWeekStart: Date,
        selectedDays: Set<Int>,
        onboarding: OnboardingData? = nil,
        now: Date = Date()
    ) -> GeneratedPlan {
        guard !selectedDays.isEmpty,
              let planStart = planStart(of: existing)
        else { return existing }
        let closingWeekStart = rawClosingWeekStart.mondayFloor()
        let closing = planWeekNumber(of: closingWeekStart, planStart: planStart)
        let next = closing + 1
        var targets = weeklyTargets(of: existing)
        let totalWeeks = targets.count
        // Plan over (or not started): nothing to adapt.
        guard closing >= 1, next <= totalWeeks else { return existing }

        // All runs of the closing week = what was PLANNED. Only completed ones
        // count as load: skipped runs don't count as done.
        let thisWeekRuns = runs(in: existing, weekStart: closingWeekStart)
        guard !thisWeekRuns.isEmpty else { return existing }
        let thisWeekCompleted = thisWeekRuns.filter { $0.status == .completed }

        // Compute TRIMP using real user metrics (age -> maxHR, gender, avgHR per run)
        let ob = onboarding ?? OnboardingStore.load()
        let age = ob?.personalInfo.age ?? 0
        let derivedMaxHR = TRIMP.maxHeartRate(for: ob)  // user's own value, else 220 − age
        let derivedGender: TRIMPGender = {
            let g = (ob?.personalInfo.gender ?? "").lowercased()
            if g.hasPrefix("fem") { return .female } else { return .male }
        }()
        func load(_ runs: [ScheduledRun]) -> Double {
            TRIMP.totalTRIMP(for: runs, maxHR: derivedMaxHR, gender: derivedGender)
        }

        let thisWeekTRIMP = load(thisWeekCompleted)
        let plannedMinutes = plannedWeeklyMinutes(thisWeekRuns)
        let completedMinutes = WeeklyPlanner.estimatedWeeklyMinutes(from: thisWeekCompleted)
        let completionRatio = plannedMinutes > 0
            ? Double(completedMinutes) / Double(plannedMinutes) : 0

        // Reference = previous comparable week: not a deload/taper week, and
        // not a partial first week (the plan started mid-week).
        func isComparable(_ w: Int) -> Bool {
            guard w >= 1, weekKind(w, plan: existing.plan, totalWeeks: totalWeeks) == .build else { return false }
            if w == 1 {
                let planned = plannedWeeklyMinutes(runs(in: existing, weekStart: planStart))
                return Double(planned) >= 0.9 * Double(targets[0])
            }
            return true
        }
        var referenceWeek = closing - 1
        while referenceWeek >= 1 && !isComparable(referenceWeek) { referenceWeek -= 1 }
        let referenceRuns: [ScheduledRun] = referenceWeek >= 1
            ? runs(in: existing, weekStart: planStart.addingWeeks(referenceWeek - 1)) : []
        let referenceTRIMP = load(referenceRuns.filter { $0.status == .completed })
        let referenceMinutes = referenceWeek >= 1 ? targets[referenceWeek - 1] : 0

        let closingKind = weekKind(closing, plan: existing.plan, totalWeeks: totalWeeks)
        let nextKind = weekKind(next, plan: existing.plan, totalWeeks: totalWeeks)
        let nextTarget: Int
        if closingKind != WeekKind.build || nextKind != WeekKind.build {
            // Into or out of a deload, or tapering: the plan's own shape
            // decides (already scaled by earlier adaptations).
            nextTarget = targets[next - 1]
        } else {
            nextTarget = AdaptationEngine.nextWeekMinutes(
                // First adaptive week (or a reference week with nothing done):
                // treat the closing week as its own baseline.
                lastWeekTRIMP: referenceTRIMP > 0 ? referenceTRIMP : thisWeekTRIMP,
                thisWeekTRIMP: thisWeekTRIMP,
                // Base = what the closing week was meant to be (a partial
                // first week still counts as a full week's intent).
                lastWeekMinutes: targets[closing - 1],
                runningFrequency: selectedDays.count,
                completionRatio: completionRatio,
                referenceMinutes: referenceMinutes > 0 ? referenceMinutes : nil
            )
        }

        // Carry the change through every later week.
        let factor = targets[next - 1] > 0 ? Double(nextTarget) / Double(targets[next - 1]) : 1
        for k in (next - 1)..<totalWeeks {
            targets[k] = max(1, Int((Double(targets[k]) * factor).rounded()))
        }
        targets[next - 1] = nextTarget

        #if DEBUG
            print("[ADAPT] age=\(age), gender=\(derivedGender), maxHR=\(Int(derivedMaxHR))")
            print("[ADAPT] Week \(closing): TRIMP=\(String(format: "%.2f", thisWeekTRIMP)) ref=\(String(format: "%.2f", referenceTRIMP)) planned=\(plannedMinutes) done=\(completedMinutes) → week \(next) target=\(nextTarget) (\(nextKind))")
        #endif

        let rebuilt = rebuild(
            existing: existing, plan: existing.plan, planStart: planStart, fromWeek: next,
            targets: targets, selectedDays: selectedDays,
            today: Calendar.current.startOfDay(for: now),
            pace: PaceRecommendationHelper.recommendedPaceSecondsPerKm(plan: existing)
        )
        return GeneratedPlan(plan: existing.plan, runs: rebuilt, weeklyTargetMinutes: targets,
                             blockStartDate: existing.blockStartDate)
    }

    /// Adapts after the previous Monday week (the one that closed before
    /// `now`). Kept for callers/tests that work on "last week".
    static func applyWeeklyAdaptationIfDue(
        existing: GeneratedPlan,
        selectedDays: Set<Int>,
        now: Date = Date(),
        onboarding: OnboardingData? = nil
    ) -> GeneratedPlan {
        applyWeeklyAdaptation(
            existing: existing,
            closingWeekStart: now.mondayFloor().addingWeeks(-1),
            selectedDays: selectedDays,
            onboarding: onboarding,
            now: now
        )
    }
}

// MARK: - Plan shape

extension PlanMapper {
    /// Every 4th week of a plan is a deload (recovery) week.
    static let deloadEveryNWeeks = 4
    /// Weekly volume increase between build weeks (well under the 10% rule).
    static let weeklyProgression = 1.05

    static func isDeloadWeek(_ weekNumber: Int) -> Bool {
        weekNumber > 0 && weekNumber % deloadEveryNWeeks == 0
    }

    enum WeekKind: Equatable, CustomStringConvertible {
        case build
        case deload
        /// Share of peak volume.
        case taper(Double)

        var description: String {
            switch self {
            case .build: return "build"
            case .deload: return "deload"
            case .taper(let f): return "taper \(Int(f * 100))%"
            }
        }
    }

    static func planLengthWeeks(for plan: Plan) -> Int {
        plan == .halfMarathonPrep ? 10 : 8
    }

    /// Half Marathon: last two weeks taper (80%, then 60% of peak) and the two
    /// weeks before the taper are never a deload. Otherwise every 4th week is
    /// a deload.
    static func weekKind(_ w: Int, plan: Plan, totalWeeks: Int) -> WeekKind {
        if plan == .halfMarathonPrep && totalWeeks >= 4 {
            if w == totalWeeks { return .taper(0.6) }
            if w == totalWeeks - 1 { return .taper(0.8) }
            if w >= totalWeeks - 3 { return .build }
        }
        return isDeloadWeek(w) ? .deload : .build
    }

    /// Intended minutes for weeks 1…weeks: +5% per build week, a deload is
    /// 80% of the week before, the week after a deload returns to the
    /// pre-deload level, taper weeks are a share of the peak.
    static func weeklyMinutesCurve(start: Int, weeks: Int, plan: Plan) -> [Int] {
        guard weeks > 0 else { return [] }
        var out: [Int] = []
        var level = Double(max(start, 1))
        var peak = level
        var previous: WeekKind?
        for w in 1...weeks {
            let kind = weekKind(w, plan: plan, totalWeeks: weeks)
            switch kind {
            case .build:
                if w > 1 && previous == .build { level *= weeklyProgression }
                peak = max(peak, level)
                out.append(Int(level.rounded()))
            case .deload:
                out.append(Int((level * AdaptationEngine.deloadFactor).rounded()))
            case .taper(let share):
                out.append(Int((peak * share).rounded()))
            }
            previous = kind
        }
        return out
    }

    /// Starting fitness from the onboarding personal best, normalised to a 5K
    /// time with Riegel's formula (t2 = t1 × (d2/d1)^1.06).
    enum FitnessLevel: Equatable {
        case beginner, intermediate, advanced

        init(personalBest pb: PersonalBest) {
            guard pb.distanceKm > 0, pb.durationSeconds > 0 else {
                self = .beginner
                return
            }
            let fiveK = Double(pb.durationSeconds) * pow(5.0 / pb.distanceKm, 1.06)
            switch fiveK {
            case ..<(25 * 60): self = .advanced
            case ..<(35 * 60): self = .intermediate
            default: self = .beginner
            }
        }

        /// Average session length in week 1.
        var sessionMinutes: Int {
            switch self {
            case .beginner: return 30
            case .intermediate: return 40
            case .advanced: return 50
            }
        }
    }

    /// Intended minutes per week. Stored on new plans; for plans saved before
    /// that, weeks with runs use their planned minutes and later weeks follow
    /// the curve from the last of them. At least 8 weeks either way.
    static func weeklyTargets(of plan: GeneratedPlan) -> [Int] {
        if let stored = plan.weeklyTargetMinutes, !stored.isEmpty { return stored }
        guard let first = planStart(of: plan),
              let last = plan.runs.map(\.date).max()?.mondayFloor()
        else { return [] }
        let spanWeeks = planWeekNumber(of: last, planStart: first)
        let totalWeeks = max(spanWeeks, 8)
        var targets: [Int] = []
        var lastKnown = (week: 0, minutes: 0)
        for w in 1...totalWeeks {
            let planned = plannedWeeklyMinutes(runs(in: plan, weekStart: first.addingWeeks(w - 1)))
            if planned > 0 {
                targets.append(planned)
                lastKnown = (w, planned)
            } else if lastKnown.week > 0 {
                let curve = weeklyMinutesCurve(start: 100, weeks: totalWeeks, plan: plan.plan)
                let ratio = Double(curve[w - 1]) / Double(curve[lastKnown.week - 1])
                targets.append(max(1, Int((Double(lastKnown.minutes) * ratio).rounded())))
            } else {
                targets.append(WeeklyPlanner.defaultZ2MinutesSeed)
            }
        }
        return targets
    }
}

// MARK: - Lookups

extension PlanMapper {
    /// 1-based plan week containing `date` (week 1 = week of the first run).
    static func weekNumber(containing date: Date, in plan: GeneratedPlan) -> Int? {
        guard let planStart = planStart(of: plan) else { return nil }
        return planWeekNumber(of: date.mondayFloor(), planStart: planStart)
    }

    /// Training weekdays (Calendar ints, Sun=1) when the onboarding copy is
    /// missing: the days of the upcoming planned runs, else of the latest runs.
    static func inferSelectedDays(from plan: GeneratedPlan, now: Date = Date()) -> Set<Int> {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let horizon = today.addingDays(14)
        let upcoming = plan.runs.filter { $0.status == .planned && $0.date >= today && $0.date < horizon }
        let sample = upcoming.isEmpty ? Array(plan.runs.sorted { $0.date < $1.date }.suffix(14)) : upcoming
        return Set(sample.map { cal.component(.weekday, from: $0.date) })
    }
}

// MARK: - Building

private extension PlanMapper {
    static func buildWeek(
        plan: Plan, weekNumber w: Int, totalWeeks: Int, planStart: Date,
        selectedDays: Set<Int>, minutes: Int, pace: Double?
    ) -> [ScheduledRun] {
        WeeklyPlanner.week(
            plan: plan,
            weekStart: planStart.addingWeeks(w - 1),
            weekKind: weekKind(w, plan: plan, totalWeeks: totalWeeks),
            weekNumber: w,
            selectedDays: selectedDays,
            totalMinutes: minutes,
            paceSecPerKm: pace
        )
    }

    /// Rebuilds weeks `fromWeek`…end. Runs that aren't planned, or are dated
    /// before today, are kept untouched; no new run lands on a day that
    /// already has a kept run. A new run on the same day as a planned run it
    /// replaces keeps that run's id, so a session already sent to the watch
    /// still matches.
    static func rebuild(
        existing: GeneratedPlan, plan: Plan, planStart: Date, fromWeek: Int,
        targets: [Int], selectedDays: Set<Int>, today: Date, pace: Double?
    ) -> [ScheduledRun] {
        let cal = Calendar.current
        let rebuildFrom = planStart.addingWeeks(fromWeek - 1)
        func isReplaceable(_ r: ScheduledRun) -> Bool {
            r.status == .planned && r.date >= today && r.date >= rebuildFrom
        }
        let kept = existing.runs.filter { !isReplaceable($0) }
        let replaced = existing.runs.filter(isReplaceable)

        var keptDays = Set(kept.map { cal.startOfDay(for: $0.date) })
        var reusableIDs: [Date: String] = [:]
        for r in replaced { reusableIDs[cal.startOfDay(for: r.date)] = r.id }

        var fresh: [ScheduledRun] = []
        if fromWeek <= targets.count {
            for w in fromWeek...targets.count {
                for var run in buildWeek(plan: plan, weekNumber: w, totalWeeks: targets.count,
                                         planStart: planStart, selectedDays: selectedDays,
                                         minutes: targets[w - 1], pace: pace) {
                    let day = cal.startOfDay(for: run.date)
                    guard run.date >= today, !keptDays.contains(day) else { continue }
                    if let id = reusableIDs[day] { run.id = id }
                    keptDays.insert(day)
                    fresh.append(run)
                }
            }
        }
        return (kept + fresh).sorted { $0.date < $1.date }
    }
}

// MARK: - Week helpers

/// 1-based week number of `weekStart` relative to the plan's first Monday.
private func planWeekNumber(of weekStart: Date, planStart: Date) -> Int {
    let days = Calendar.current.dateComponents([.day], from: planStart, to: weekStart).day ?? 0
    return Int((Double(days) / 7.0).rounded(.down)) + 1
}

/// Prescribed minutes of a week (template targets, whatever the status).
private func plannedWeeklyMinutes(_ runs: [ScheduledRun]) -> Int {
    let sec = runs.reduce(0) { $0 + ($1.template.targetDurationSec ?? 0) }
    return Int((Double(sec) / 60.0).rounded())
}

private func runs(in plan: GeneratedPlan, weekStart: Date) -> [ScheduledRun] {
    let weekEnd = weekStart.addingDays(7)
    return plan.runs.filter { $0.date >= weekStart && $0.date < weekEnd }
}

// MARK: - Date helpers

private extension Date {
    func mondayFloor() -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2 // Monday
        let weekday = cal.component(.weekday, from: self)
        let delta = (weekday == 1) ? -6 : (2 - weekday) // shift Sunday back 6, otherwise to Monday
        let start = cal.date(byAdding: .day, value: delta, to: self)!
        return cal.startOfDay(for: start)
    }
    func addingDays(_ n: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: n, to: self)!
    }
    func addingWeeks(_ n: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: 7*n, to: self)!
    }
}
