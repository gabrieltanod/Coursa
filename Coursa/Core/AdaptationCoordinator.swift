//
//  AdaptationCoordinator.swift
//  Coursa
//
//  Created by Gabriel Tanod on 13/11/25.
//
//  Summary
//  -------
//  Decides when a week is ready for the user-confirmed weekly review, and
//  applies the adjustment when the user accepts it. Nothing adapts without
//  the user's confirmation.
//
//  Rules
//  -----
//  - The current week is ready once its last run is completed and 2 hours
//    have passed since that run.
//  - Otherwise the previous week is ready (whatever happened to its last run,
//    e.g. skipped), as long as it had runs.
//  - A week is reviewed once ("Adjust" or "Keep current"), and only if the
//    plan has a week after it.
//

import Foundation

enum AdaptationCoordinator {
    static let reviewDelay: TimeInterval = 2 * 60 * 60
    private static let reviewedKeyPrefix = "coursa.adaptation.reviewed."

    /// Monday of the week awaiting review, or nil.
    static func pendingReviewWeek(
        plan: GeneratedPlan,
        now: Date = Date(),
        defaults: UserDefaults = .standard
    ) -> Date? {
        let thisWeek = now.mondayFloor()
        let lastWeek = thisWeek.addingDays(-7)

        func isEligible(_ weekStart: Date) -> Bool {
            guard !isReviewed(weekStart: weekStart, defaults: defaults),
                  !runs(in: plan, weekStart: weekStart).isEmpty,
                  let week = PlanMapper.weekNumber(containing: weekStart, in: plan)
            else { return false }
            return week >= 1 && week < PlanMapper.weeklyTargets(of: plan).count
        }

        if let last = runs(in: plan, weekStart: thisWeek).max(by: { $0.date < $1.date }),
           last.status == .completed,
           now.timeIntervalSince(last.date) >= reviewDelay,
           isEligible(thisWeek) {
            return thisWeek
        }
        if isEligible(lastWeek) { return lastWeek }
        return nil
    }

    static func isReviewed(weekStart: Date, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: reviewedKey(for: weekStart))
    }

    static func markReviewed(weekStart: Date, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: reviewedKey(for: weekStart))
    }

    static func reviewedKey(for weekStart: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return reviewedKeyPrefix + f.string(from: weekStart.mondayFloor())
    }

    /// Training days for adaptation: onboarding's, else inferred from the plan.
    static func selectedDays(onboarding: OnboardingData?, plan: GeneratedPlan, now: Date = Date()) -> Set<Int> {
        if let days = onboarding?.trainingPrefs.selectedDays, !days.isEmpty { return days }
        return PlanMapper.inferSelectedDays(from: plan, now: now)
    }

    /// The adjustment the user accepted: adapts the weeks after `weekStart`.
    static func applyAdjustment(
        plan: GeneratedPlan,
        weekStart: Date,
        onboarding: OnboardingData?,
        now: Date = Date()
    ) -> GeneratedPlan {
        PlanMapper.applyWeeklyAdaptation(
            existing: plan,
            closingWeekStart: weekStart,
            selectedDays: selectedDays(onboarding: onboarding, plan: plan, now: now),
            onboarding: onboarding,
            now: now
        )
    }
}

// local helpers
private func runs(in plan: GeneratedPlan, weekStart: Date) -> [ScheduledRun] {
    let weekEnd = weekStart.addingDays(7)
    return plan.runs.filter { $0.date >= weekStart && $0.date < weekEnd }
}
private extension Date {
    func mondayFloor() -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2
        let weekday = cal.component(.weekday, from: self)
        let delta = (weekday == 1) ? -6 : (2 - weekday)
        let start = cal.date(byAdding: .day, value: delta, to: self)!
        return cal.startOfDay(for: start)
    }
    func addingDays(_ n: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: n, to: self)!
    }
}
