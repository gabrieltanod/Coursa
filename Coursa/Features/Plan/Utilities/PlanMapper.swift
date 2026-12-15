//
//  PlanMapper.swift
//  Coursa
//
//  Created by Gabriel Tanod on 24/10/25.
//
//  Summary
//  -------
//  PlanMapper converts plan intent (selected goal, start date, chosen days)
//  into concrete, chronological runs. It also supports safe, partial
//  regeneration of only-future sessions and a weekly adaptation flow.
//  Weeks are Monday-based; regeneration is capped to 16 weeks and Zone-2-only.
//
//  Responsibilities
//  ----------------
//  - Initial plan generation during onboarding (still returns [ScheduledRun]).
//  - "Preserve the past" rule: keep completed/skipped/old sessions intact.
//  - Weekly adaptation: after the last run of a week completes (+2h), compute
//    next week’s target with +10% cap and generate runs on selected days.
//  - Enforce max horizon (16 weeks), Zone-2-only v1.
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
        
        // v1 keeps your original length logic for first build
        let frequency     = data.trainingPrefs.daysPerWeek
        let durationWeeks = selectedPlan == .halfMarathonPrep ? 10 : 8
        let totalSessions = frequency * durationWeeks
        // New users have no run history yet, so this is the 7:30/km fallback;
        // distances are re-estimated as real runs come in.
        let pace = PaceRecommendationHelper.fallbackPaceSecondsPerKm
        let weekTemplate  = weekTemplate(for: selectedPlan, frequency: frequency, paceSecPerKm: pace)
        
        let runs = makeSchedule(
            template: weekTemplate,
            // Start on the chosen day itself. Flooring to Monday scheduled
            // runs before the start date (i.e. in the past).
            startDate: Calendar.current.startOfDay(for: data.startDate),
            selectedDays: data.trainingPrefs.selectedDays,
            totalSessions: totalSessions
        )
        return GeneratedPlan(plan: selectedPlan, runs: runs)
    }
    
    // === Manage Plan / schedule change (preserve past) ===
    static func regeneratePlan(
        existing: GeneratedPlan,
        newPlan: Plan? = nil,
        newSelectedDays: Set<Int>,
        today: Date = Date()
    ) -> GeneratedPlan {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: today)
        
        // 1) Lock history
        let locked = existing.runs.filter { $0.date < todayStart }
        
        // 2) Keep plan or swap if changed
        let plan = newPlan ?? existing.plan
        
        // 3) Determine remaining horizon: preserve original plan length
        let planStart = (existing.runs.first?.date ?? todayStart).mondayFloor()
        let planEnd = (existing.runs.last?.date ?? todayStart).mondayFloor()
        
        // Original plan duration in weeks, counting both the first and the last
        // week (Mon 1st week → Mon last week is N-1 weeks apart; the old code
        // used N-1, which shrank a 10-week plan to 9).
        let daysSpan = cal.dateComponents([.day], from: planStart, to: planEnd).day ?? 49
        let originalWeeks = daysSpan / 7 + 1
        let endLimit = planStart.addingWeeks(max(originalWeeks, 8))  // preserve original length, min 8 weeks
        
        // 4) Frequency from selected days
        let frequency = max(newSelectedDays.count, 1)
        
        // 5) Build future from today to endLimit using Zone-2-only weekly planner
        var future: [ScheduledRun] = []
        var cursor = todayStart.mondayFloor() // start next/full week from this Monday
        
        // If we’re mid-week, still plan sessions >= today (preserve exact future boundary)
        while cursor < endLimit {
            let nextWeekSessions = WeeklyPlanner.zone2Week(
                weekStart: cursor,
                selectedDays: newSelectedDays,
                frequency: frequency,
                // Seed: keep simple—use your previous typical total (~150min) for v1
                totalZ2Minutes: WeeklyPlanner.defaultZ2MinutesSeed,
                paceSecPerKm: PaceRecommendationHelper.recommendedPaceSecondsPerKm(plan: existing)
            )
            future += nextWeekSessions.filter { $0.date >= todayStart }
            cursor = cursor.addingWeeks(1)
        }
        
        // 6) Stitch back (keep chronology)
        let all = (locked + future).sorted { $0.date < $1.date }
        return GeneratedPlan(plan: plan, runs: all)
    }
    
    // === Weekly adaptation application ===
    // Call this when the scheduled +2h job fires after the last run of a week.
    static func applyWeeklyAdaptationIfDue(
        existing: GeneratedPlan,
        selectedDays: Set<Int>,
        now: Date = Date(),
        onboarding: OnboardingData? = nil
    ) -> GeneratedPlan {
        // If already beyond 16 weeks, bail
        guard let firstDate = existing.runs.map(\.date).min() else { return existing }
        let planStart = firstDate.mondayFloor()
        let limit     = planStart.addingWeeks(16)
        if now >= limit { return existing }
        
        // Find the week that just closed (the previous Monday week)
        let closingWeekStart = now.mondayFloor().addingWeeks(-1)
        let closingWeekEnd   = closingWeekStart.addingDays(7)
        
        // If user did not complete the last run of that week, do nothing.
        guard isLastRunOfWeekCompleted(plan: existing, weekStart: closingWeekStart) else {
            return existing
        }
        
        // All runs of the closing week = what was PLANNED. Only completed ones
        // count as load: skipped/planned runs used to be counted at their
        // target duration, so skipping looked like full compliance.
        let thisWeekRuns = runs(in: existing, weekStart: closingWeekStart)
        guard !thisWeekRuns.isEmpty else { return existing }
        let thisWeekCompleted = thisWeekRuns.filter { $0.status == .completed }

        // Compute TRIMP using real user metrics (age -> maxHR, gender, avgHR per run)
        let ob = onboarding ?? OnboardingStore.load()
        let age = ob?.personalInfo.age ?? 0
        let derivedMaxHR: Double = age > 0 ? Double(220 - age) : 200 // fallback if missing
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

        // Week numbers (1-based) from the plan's first Monday, for deloads.
        let closingWeekNumber = weekNumber(of: closingWeekStart, planStart: planStart)
        let nextWeekNumber = closingWeekNumber + 1

        // Reference = previous comparable week. A deload week isn't comparable
        // (it's deliberately lighter), so skip back over it.
        var referenceStart = closingWeekStart.addingWeeks(-1)
        if isDeloadWeek(weekNumber(of: referenceStart, planStart: planStart)) {
            referenceStart = referenceStart.addingWeeks(-1)
        }
        let referenceRuns = runs(in: existing, weekStart: referenceStart)
        let referenceTRIMP = load(referenceRuns.filter { $0.status == .completed })
        let referenceMinutes = plannedWeeklyMinutes(referenceRuns)

        let nextTarget: Int
        if isDeloadWeek(closingWeekNumber), referenceMinutes > 0 {
            // Coming out of a deload: return to the pre-deload level.
            nextTarget = referenceMinutes
        } else {
            nextTarget = AdaptationEngine.nextWeekMinutes(
                // First adaptive week (or a reference week with nothing done):
                // treat the closing week as its own baseline.
                lastWeekTRIMP: referenceTRIMP > 0 ? referenceTRIMP : thisWeekTRIMP,
                thisWeekTRIMP: thisWeekTRIMP,
                lastWeekMinutes: plannedMinutes,
                runningFrequency: selectedDays.count,
                completionRatio: completionRatio,
                referenceMinutes: referenceMinutes > 0 ? referenceMinutes : nil,
                isDeloadWeek: isDeloadWeek(nextWeekNumber)
            )
        }

        #if DEBUG
            print("[ADAPT] Derived user params — age=\(age), gender=\(derivedGender), maxHR=\(Int(derivedMaxHR))")
            print("[ADAPT] Week \(closingWeekNumber): TRIMP=\(String(format: "%.2f", thisWeekTRIMP)) ref=\(String(format: "%.2f", referenceTRIMP)) planned=\(plannedMinutes) done=\(completedMinutes) → week \(nextWeekNumber) target=\(nextTarget)\(isDeloadWeek(nextWeekNumber) ? " (deload)" : "")")
        #endif

        // Write the NEXT week (the current Monday window)
        let nextWeekStart = closingWeekStart.addingWeeks(1)
        let nextWeek = WeeklyPlanner.zone2Week(
            weekStart: nextWeekStart,
            selectedDays: selectedDays,
            frequency: max(selectedDays.count, 1),
            totalZ2Minutes: nextTarget,
            paceSecPerKm: PaceRecommendationHelper.recommendedPaceSecondsPerKm(plan: existing)
        )
        
        // Merge: lock < nextWeekStart, replace future of that week only
        let locked = existing.runs.filter { $0.date < nextWeekStart }
        let future = existing.runs.filter { $0.date >= nextWeekStart }
        // drop any sessions inside [nextWeekStart, nextWeekStart+7)
        let keptFuture = future.filter { $0.date >= nextWeekStart.addingDays(7) }
        
        let merged = (locked + nextWeek + keptFuture).sorted { $0.date < $1.date }
        return GeneratedPlan(plan: existing.plan, runs: merged)
    }
}

// MARK: - Private (original onboarding helpers kept for back-compat)

private extension PlanMapper {
    
    // Your original weekly template logic (still used for onboarding only)
    static func weekTemplate(for plan: Plan, frequency: Int, paceSecPerKm: Double) -> [RunTemplate] {
        // Distance = planned duration at the runner's Zone 2 pace (was a
        // fixed 5 km / 10 km regardless of duration).
        func km(_ min: Int) -> Double? {
            RunTemplate.estimatedDistanceKm(durationSec: min * 60, paceSecPerKm: paceSecPerKm)
        }
        func easy(_ min: Int, _ z: HRZone = .z2) -> RunTemplate {
            .init(name: "Easy Run", kind: .easy, focus: .base, targetDurationSec: min*60, targetDistanceKm: km(min), targetHRZone: z, notes: reliableNotesEasyRun)
        }
        
        let reliableNotesEasyRun: String = """
        The main purpose of the easy run is not speed, but volume and consistency. By running slowly, you stimulate key physiological adaptations:

        • Capillarization: You grow more capillaries (tiny blood vessels) around your muscle fibers, improving oxygen and nutrient delivery, and waste removal.
        • Connective Tissue Strength: You safely strengthen your muscles, tendons, and ligaments to handle higher training loads later.
        """
        
        func long(_ min: Int) -> RunTemplate {
            .init(
                name: "Long Run",
                kind: .long,
                focus: .endurance,
                targetDurationSec: min*60,
                targetDistanceKm: km(min),
                targetHRZone: .z2,
                notes: reliableNotesLongRun
            )
        }
        
        let reliableNotesLongRun: String = """
        The purpose of the Long Run is multi-faceted, extending beyond basic aerobic fitness:
        
        • Maximal Fat Oxidation: You maximize the training effect of using fat as fuel, building fat-burning efficiency that is critical for avoiding "hitting the wall" in a race.
        • Musculoskeletal Toughness: The prolonged, repetitive impact strengthens connective tissues (tendons, ligaments, bones) and muscles to resist fatigue and injury over race distance.
        """
        
        func tempo(_ min: Int) -> RunTemplate {
            .init(name: "Tempo Run", kind: .tempo, focus: .speed, targetDurationSec: min*60, targetHRZone: .z3, notes: "Sustained medium-hard effort (Zone 3). Improves lactate threshold and pace control.")
        }
        func intervals(_ min: Int) -> RunTemplate {
            .init(name: "Interval Run", kind: .intervals, focus: .speed, targetDurationSec: min*60, targetHRZone: .z4, notes: "Alternating bursts of high-intensity (Zone 4) and recovery. Builds VO₂ max and speed.")
        }
        func recovery(_ min: Int) -> RunTemplate {
            .init(name: "Recovery Jog", kind: .recovery, focus: .base, targetDurationSec: min*60, targetDistanceKm: km(min), targetHRZone: .z1, notes: "Very light effort (Zone 1). Promotes circulation and muscle repair between hard days.")
        }
        func maf(_ min: Int) -> RunTemplate {
            .init(name: "MAF Training", kind: .maf, focus: .endurance, targetDurationSec: min*60, targetDistanceKm: km(min), targetHRZone: .z2, notes: "In the initial stages of Maximum Aerobic Function (MAF) training, a runner must often significantly slow down their pace to stay within the target heart rate. The training is successful when, over time, the runner can maintain the same low heart rate while running at a faster pace. This indicates a more efficient aerobic system.")
        }
        
        switch plan {
        case .baseBuilder, .endurance:
            var t = [easy(30), easy(30), long(60), maf(45)]
            if frequency > t.count { t += Array(repeating: easy(25, .z1), count: frequency - t.count) }
            return t
        case .speed:
            var t = [easy(30), easy(30), long(60), tempo(60), maf(45)]
            if frequency > t.count { t += Array(repeating: easy(25, .z1), count: frequency - t.count) }
            return t
        case .halfMarathonPrep:
            var t = [tempo(25), intervals(30), easy(35), long(75), recovery(20)]
            if frequency > t.count { t += Array(repeating: easy(25, .z1), count: frequency - t.count) }
            return t
        }
    }
    
    static func makeSchedule(
        template: [RunTemplate],
        startDate: Date,
        selectedDays: Set<Int>,
        totalSessions: Int
    ) -> [ScheduledRun] {
        var result: [ScheduledRun] = []
        let cal = Calendar.current
        var date = startDate
        var i = 0
        
        while result.count < totalSessions {
            if selectedDays.contains(cal.component(.weekday, from: date)) {
                result.append(ScheduledRun(date: date, template: template[i % template.count]))
                i += 1
            }
            date = cal.date(byAdding: .day, value: 1, to: date)!
        }
        return result
    }
}

// MARK: - Week helpers

extension PlanMapper {
    /// Every 4th week of a plan is a deload (recovery) week.
    static let deloadEveryNWeeks = 4

    static func isDeloadWeek(_ weekNumber: Int) -> Bool {
        weekNumber > 0 && weekNumber % deloadEveryNWeeks == 0
    }
}

/// 1-based week number of `weekStart` relative to the plan's first Monday.
private func weekNumber(of weekStart: Date, planStart: Date) -> Int {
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

private func isLastRunOfWeekCompleted(plan: GeneratedPlan, weekStart: Date) -> Bool {
    let week = runs(in: plan, weekStart: weekStart)
    guard !week.isEmpty else { return false }
    // “last run of the week” means: the latest-dated run inside the week is completed
    guard let last = week.max(by: { $0.date < $1.date }) else { return false }
    return last.status == .completed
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
