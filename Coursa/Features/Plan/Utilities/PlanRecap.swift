//
//  PlanRecap.swift
//  Coursa
//
//  Summary
//  -------
//  Numbers for the "Plan complete" screen, from the current block's runs.
//

import Foundation

struct PlanRecap: Equatable {
    var plan: Plan
    var weeks: Int
    var completedRuns: Int
    var totalRuns: Int
    var totalKm: Double
    var totalMinutes: Int
    /// Share of recorded run time spent in Zone 1–2 (0…1), nil without HR data.
    var easyShare: Double?
    var longestRunKm: Double
    var longestRunMinutes: Int
    /// Longest streak of planned runs completed in a row.
    var bestStreak: Int
    /// Weeks with at least one completed run ÷ weeks.
    var consistency: Double
    /// Completed minutes: first full week vs best week.
    var firstWeekMinutes: Int
    var bestWeekMinutes: Int

    var completionRate: Double { totalRuns > 0 ? Double(completedRuns) / Double(totalRuns) : 0 }

    var growth: Double? {
        guard firstWeekMinutes > 0, bestWeekMinutes > firstWeekMinutes else { return nil }
        return Double(bestWeekMinutes) / Double(firstWeekMinutes) - 1
    }

    /// A short headline for the result.
    var headline: String {
        switch completionRate {
        case 0.9...: return "You nailed it."
        case 0.7..<0.9: return "Strong, steady block."
        case 0.4..<0.7: return "Solid foundation."
        default: return "Every run counts."
        }
    }

    static func make(from generated: GeneratedPlan) -> PlanRecap {
        let runs = PlanMapper.blockRuns(of: generated).sorted { $0.date < $1.date }
        let done = runs.filter { $0.status == .completed }
        let minutes = { (r: ScheduledRun) -> Int in (r.actual.elapsedSec ?? 0) / 60 }

        var zoneTotal = 0.0, easy = 0.0
        for r in done {
            for (zone, sec) in r.actual.zoneDuration {
                zoneTotal += sec
                if zone <= 2 { easy += sec }
            }
        }

        var streak = 0, best = 0
        for r in runs {
            if r.status == .completed { streak += 1; best = max(best, streak) }
            else if r.status == .skipped { streak = 0 }
        }

        // completed minutes per block week
        var perWeek: [Int: Int] = [:]
        let start = PlanMapper.planStart(of: generated) ?? runs.first?.date ?? Date()
        for r in done {
            let w = (Calendar.current.dateComponents([.day], from: start, to: r.date).day ?? 0) / 7
            perWeek[w, default: 0] += minutes(r)
        }
        let weeks = generated.weeklyTargetMinutes?.count
            ?? Set(runs.map { (Calendar.current.dateComponents([.day], from: start, to: $0.date).day ?? 0) / 7 }).count

        return PlanRecap(
            plan: generated.plan,
            weeks: weeks,
            completedRuns: done.count,
            totalRuns: runs.count,
            totalKm: done.reduce(0) { $0 + ($1.actual.distanceKm ?? 0) },
            totalMinutes: done.reduce(0) { $0 + minutes($1) },
            easyShare: zoneTotal > 0 ? easy / zoneTotal : nil,
            longestRunKm: done.map { $0.actual.distanceKm ?? 0 }.max() ?? 0,
            longestRunMinutes: done.map(minutes).max() ?? 0,
            bestStreak: best,
            consistency: weeks > 0 ? Double(perWeek.filter { $0.value > 0 }.count) / Double(weeks) : 0,
            firstWeekMinutes: perWeek[0] ?? perWeek[1] ?? 0,
            bestWeekMinutes: perWeek.values.max() ?? 0
        )
    }
}
