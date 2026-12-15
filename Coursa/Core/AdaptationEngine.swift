//
//  AdaptationEngine.swift
//  Coursa
//
//  Created by Gabriel Tanod on 12/11/25.
//
//  Summary
//  -------
//  Decides next week's total work based on last week's load,
//  capped at +10% growth.
//
//  Responsibilities
//  ----------------
//  - Input: last week's TRIMP or total Zone-2 minutes.
//  - Output: next week's Zone-2 minute target.
//  - Apply growth cap (+10%), completion guard and deload weeks.
//  - Keep logic simple and deterministic for v1.
//
import Foundation

enum AdaptationEngine {
    // Growth cap +10% (never exceeded by an increase)
    private static let cap: Double = 1.10
    // Progression step for a good week (PRD)
    private static let progression: Double = 1.05
    // Deload weeks drop volume by 20%
    static let deloadFactor: Double = 0.80
    // Below this share of planned minutes actually done, don't progress
    static let minimumCompletion: Double = 0.80

    /// Next week's total minutes.
    ///
    /// - Parameters:
    ///   - lastWeekTRIMP: reference load (the previous comparable week).
    ///   - thisWeekTRIMP: load of the week that just closed (completed runs only).
    ///   - lastWeekMinutes: BASE minutes, i.e. the week that just closed. The
    ///     mapper passes that week's *planned* minutes. (Used to be the week
    ///     before, so the base was two weeks stale.)
    ///   - runningFrequency: sessions per week (kept for API compatibility).
    ///   - completionRatio: completed ÷ planned minutes of the closing week.
    ///     Below 80% the week repeats even if TRIMP looks fine.
    ///   - referenceMinutes: minutes of the previous comparable week. When the
    ///     runner overreached, next week is capped at +10% of this, so an
    ///     overshoot is never locked in.
    ///   - isDeloadWeek: next week is a recovery week → base × 0.8.
    ///
    /// Rules (PRD bands kept):
    /// - thisWeek < 0.9 × last → undertrained → repeat
    /// - thisWeek > 1.2 × last → overreached → repeat (capped as above)
    /// - 1.0…1.1 × last → good → +5%
    /// - anything else → repeat
    /// Then: never more than +10% over the base. The old 150-min floor is gone:
    /// it overrode the cap (100 → 150 = +50%) and forced 150 min/week on
    /// 2-day beginners.
    static func nextWeekMinutes(
        lastWeekTRIMP: Double,
        thisWeekTRIMP: Double,
        lastWeekMinutes: Int,
        runningFrequency: Int,
        completionRatio: Double? = nil,
        referenceMinutes: Int? = nil,
        isDeloadWeek: Bool = false
    ) -> Int {
        // No usable base (empty week): fall back to the v1 seed.
        guard lastWeekMinutes > 0 else {
            return WeeklyPlanner.defaultZ2MinutesSeed
        }
        let base = Double(lastWeekMinutes)

        if isDeloadWeek {
            return Int((base * deloadFactor).rounded())
        }

        let trend = trend(lastWeekTRIMP: lastWeekTRIMP, thisWeekTRIMP: thisWeekTRIMP)

        var overloadFactor: Double = (trend == .good) ? progression : 1.0
        if let ratio = completionRatio, ratio < minimumCompletion {
            overloadFactor = min(overloadFactor, 1.0)
        }

        var next = min(base * overloadFactor, base * cap)

        if trend == .overreached, let reference = referenceMinutes, reference > 0 {
            next = min(next, Double(reference) * cap)
        }

        return max(1, Int(next.rounded()))
    }

    enum Trend { case undertrained, good, overreached, ambiguous, noReference }

    static func trend(lastWeekTRIMP: Double, thisWeekTRIMP: Double) -> Trend {
        guard lastWeekTRIMP > 0 else { return .noReference }
        let ratio = thisWeekTRIMP / lastWeekTRIMP
        if ratio < 0.9 { return .undertrained }
        if ratio > 1.2 { return .overreached }
        if ratio >= 1.0 && ratio <= 1.1 { return .good }
        return .ambiguous
    }
}
