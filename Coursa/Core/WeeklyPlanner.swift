//
//  WeeklyPlanner.swift
//  Coursa
//
//  Created by Gabriel Tanod on 12/11/25.
//
//  Summary
//  -------
//  Builds one training week: splits a weekly minute target across the user's
//  selected days and picks session types for the plan's goal.
//
//  Responsibilities
//  ----------------
//  - Input: plan goal, week number, selected weekdays, total minutes.
//  - Output: chronological ScheduledRuns for that week.
//  - Long run on the last training day; quality sessions (tempo/intervals)
//    only for Speed / Half Marathon goals, spread away from the long run and
//    from each other, and capped at 20% of the week's minutes (80/20).
//  - Deload weeks are all easy.
//

import Foundation

enum WeeklyPlanner {
    /// v1 seed when no prior week found or no data.
    static let defaultZ2MinutesSeed: Int = 150  // ~ 3 x 40 + 1 x 30, etc.

    /// Estimates last week's planned minutes if completion data is poor.
    static func estimatedWeeklyMinutes(from runs: [ScheduledRun]) -> Int {
        let sumSec = runs.reduce(0) { $0 + (runDurationSec($1) ?? 0) }
        return Int((Double(sumSec) / 60.0).rounded())
    }

    /// Build a week with a mix of Easy / Long / MAF sessions (Zone 2 only).
    /// Same as `week(plan: .baseBuilder, …)`.
    static func zone2Week(
        weekStart: Date,
        selectedDays: Set<Int>,     // Calendar weekday ints, Mon=2 ... Sun=1
        frequency: Int,
        totalZ2Minutes: Int,
        paceSecPerKm: Double? = nil   // when set, each run gets an estimated distance
    ) -> [ScheduledRun] {
        week(
            plan: .baseBuilder, weekStart: weekStart, weekKind: .build, weekNumber: 1,
            selectedDays: selectedDays, totalMinutes: totalZ2Minutes,
            paceSecPerKm: paceSecPerKm
        )
    }

    /// Share of weekly minutes allowed at Zone 3+ (80/20 rule).
    static let maxQualityShare: Double = 0.20
    /// A quality session shorter than this isn't worth doing; below it the
    /// slot stays easy.
    static let minQualityMinutes = 15
    static let minSessionMinutes = 10

    /// Build one week for any goal.
    static func week(
        plan: Plan,
        weekStart: Date,
        weekKind: PlanMapper.WeekKind,
        weekNumber: Int,
        selectedDays: Set<Int>,
        totalMinutes: Int,
        paceSecPerKm: Double? = nil
    ) -> [ScheduledRun] {
        // Monday-first order. Calendar weekday ints put Sunday (1) first.
        let days = selectedDays.sorted { mondayFirstIndex($0) < mondayFirstIndex($1) }
        guard !days.isEmpty else { return [] }

        let kinds = sessionKinds(
            plan: plan, days: days, weekKind: weekKind,
            weekNumber: weekNumber, totalMinutes: totalMinutes
        )
        let minutes = distribute(totalMinutes: totalMinutes, kinds: kinds)

        var result: [ScheduledRun] = []
        for (idx, weekday) in days.enumerated() {
            let date = weekStart.dateForWeekday(weekday)
            var tmpl = template(for: kinds[idx], minutes: minutes[idx])
            if let pace = paceSecPerKm, tmpl.kind.isEasyEffort {
                tmpl.targetDistanceKm = RunTemplate.estimatedDistanceKm(
                    durationSec: tmpl.targetDurationSec, paceSecPerKm: pace
                )
            }
            result.append(ScheduledRun(date: date, template: tmpl))
        }
        return result.sorted { $0.date < $1.date }
    }

    // MARK: - Session selection

    /// Types of sessions within a week.
    enum WeekSessionKind: Equatable {
        case easy, long, maf, tempo, intervals

        var isQuality: Bool { self == .tempo || self == .intervals }

        /// Nominal minutes before scaling to the week's target.
        var weight: Int {
            switch self {
            case .easy: return 30
            case .maf: return 45
            case .long: return 60
            case .tempo, .intervals: return 30
            }
        }
    }

    /// Quality sessions a goal gets at a given frequency (before the 80/20 cap).
    static func qualitySessions(plan: Plan, frequency: Int, weekNumber: Int, weekKind: PlanMapper.WeekKind) -> [WeekSessionKind] {
        if case .deload = weekKind { return [] }
        let alternating: WeekSessionKind = weekNumber.isMultiple(of: 2) ? .intervals : .tempo
        switch plan {
        case .baseBuilder, .endurance:
            return []
        case .speed:
            if frequency >= 5 { return [.tempo, .intervals] }
            if frequency >= 3 { return [alternating] }
            return []
        case .halfMarathonPrep:
            if frequency >= 4 { return [.tempo, .intervals] }
            if frequency >= 3 { return [alternating] }
            return []
        }
    }

    static func sessionKinds(
        plan: Plan, days: [Int], weekKind: PlanMapper.WeekKind,
        weekNumber: Int, totalMinutes: Int
    ) -> [WeekSessionKind] {
        let n = days.count
        var kinds = Array(repeating: WeekSessionKind.easy, count: n)
        kinds[n - 1] = .long  // long run on the last training day
        guard n > 1 else { return kinds }

        // Quality sessions, dropped if the 80/20 budget can't fit them.
        var quality = qualitySessions(plan: plan, frequency: n, weekNumber: weekNumber, weekKind: weekKind)
        while !quality.isEmpty,
              Double(totalMinutes) * maxQualityShare / Double(quality.count) < Double(minQualityMinutes) {
            quality.removeLast()
        }
        quality = Array(quality.prefix(n - 1))

        // Place each one on the free day farthest (circularly, so Sunday's
        // long run and next Monday count as adjacent) from the long run and
        // from other quality sessions.
        let offsets = days.map(mondayFirstIndex)
        var hard: [Int] = [n - 1]
        var qualitySlots: [Int] = []
        for _ in quality {
            let free = (0..<(n - 1)).filter { !hard.contains($0) }
            guard let best = free.max(by: { a, b in
                let da = hard.map { circularDistance(offsets[a], offsets[$0]) }.min() ?? 7
                let db = hard.map { circularDistance(offsets[b], offsets[$0]) }.min() ?? 7
                return da == db ? a > b : da < db   // tie → earlier day
            }) else { break }
            hard.append(best)
            qualitySlots.append(best)
        }
        // Tempo before intervals in calendar order.
        for (slot, kind) in zip(qualitySlots.sorted(), quality) {
            kinds[slot] = kind
        }

        // One MAF session on the first remaining easy day (not for HM, whose
        // original template had none), from 3 sessions a week.
        if plan != .halfMarathonPrep, n >= 3, let i = kinds.firstIndex(of: .easy) {
            kinds[i] = .maf
        }
        return kinds
    }

    /// Splits the week's minutes by session weight, capping quality at 20%.
    static func distribute(totalMinutes: Int, kinds: [WeekSessionKind]) -> [Int] {
        guard !kinds.isEmpty else { return [] }
        let totalWeight = Double(kinds.reduce(0) { $0 + $1.weight })
        let qualityCount = kinds.filter(\.isQuality).count

        var minutes = Array(repeating: 0, count: kinds.count)
        var qualityTotal = 0
        if qualityCount > 0 {
            let capEach = Int(Double(totalMinutes) * maxQualityShare / Double(qualityCount))
            for (i, k) in kinds.enumerated() where k.isQuality {
                let scaled = Int((Double(totalMinutes) * Double(k.weight) / totalWeight).rounded())
                minutes[i] = min(scaled, capEach)
                qualityTotal += minutes[i]
            }
        }

        // The rest goes to easy-effort sessions by weight.
        let easyIdx = kinds.indices.filter { !kinds[$0].isQuality }
        let easyWeight = Double(easyIdx.reduce(0) { $0 + kinds[$1].weight })
        let easyTotal = totalMinutes - qualityTotal
        for i in easyIdx {
            minutes[i] = Int((Double(easyTotal) * Double(kinds[i].weight) / easyWeight).rounded())
        }
        // Rounding remainder goes to the long run (last easy-effort slot).
        if let last = easyIdx.last {
            minutes[last] += totalMinutes - minutes.reduce(0, +)
        }
        return minutes.map { max(minSessionMinutes, $0) }
    }

    static func circularDistance(_ a: Int, _ b: Int) -> Int {
        let d = abs(a - b) % 7
        return min(d, 7 - d)
    }

    /// Mon=0 … Sun=6 for Calendar weekday ints (Sun=1 … Sat=7).
    static func mondayFirstIndex(_ weekday: Int) -> Int {
        (weekday + 5) % 7
    }

    // MARK: - Templates

    private static let easyNotes = """
    The main purpose of the easy run is not speed, but volume and consistency. By running slowly, you stimulate key physiological adaptations:

    • Capillarization: You grow more capillaries (tiny blood vessels) around your muscle fibers, improving oxygen and nutrient delivery, and waste removal.
    • Connective Tissue Strength: You safely strengthen your muscles, tendons, and ligaments to handle higher training loads later.
    """

    private static let longNotes = """
    The purpose of the Long Run is multi-faceted, extending beyond basic aerobic fitness:

    • Maximal Fat Oxidation: You maximize the training effect of using fat as fuel, building fat-burning efficiency that is critical for avoiding "hitting the wall" in a race.
    • Musculoskeletal Toughness: The prolonged, repetitive impact strengthens connective tissues (tendons, ligaments, bones) and muscles to resist fatigue and injury over race distance.
    """

    private static let mafNotes = "In the initial stages of Maximum Aerobic Function (MAF) training, a runner must often significantly slow down their pace to stay within the target heart rate. The training is successful when, over time, the runner can maintain the same low heart rate while running at a faster pace. This indicates a more efficient aerobic system."

    static func template(for kind: WeekSessionKind, minutes: Int) -> RunTemplate {
        let sec = minutes * 60
        switch kind {
        case .easy:
            return RunTemplate(name: "Easy Run", kind: .easy, focus: .base,
                               targetDurationSec: sec, targetDistanceKm: nil,
                               targetHRZone: .z2, notes: easyNotes)
        case .long:
            return RunTemplate(name: "Long Run", kind: .long, focus: .endurance,
                               targetDurationSec: sec, targetDistanceKm: nil,
                               targetHRZone: .z2, notes: longNotes)
        case .maf:
            return RunTemplate(name: "MAF Training", kind: .maf, focus: .endurance,
                               targetDurationSec: sec, targetDistanceKm: nil,
                               targetHRZone: .z2, notes: mafNotes)
        case .tempo:
            return RunTemplate(name: "Tempo Run", kind: .tempo, focus: .speed,
                               targetDurationSec: sec, targetDistanceKm: nil,
                               targetHRZone: .z3,
                               notes: "Sustained medium-hard effort (Zone 3). Improves lactate threshold and pace control.")
        case .intervals:
            return RunTemplate(name: "Interval Run", kind: .intervals, focus: .speed,
                               targetDurationSec: sec, targetDistanceKm: nil,
                               targetHRZone: .z4,
                               notes: "Alternating bursts of high-intensity (Zone 4) and recovery. Builds VO₂ max and speed.")
        }
    }

    private static func runDurationSec(_ run: ScheduledRun) -> Int? {
        if let s = run.actual.elapsedSec { return s }
        return run.template.targetDurationSec
    }
}

// MARK: - Date helpers (Monday week)

private extension Date {
    func dateForWeekday(_ weekday: Int) -> Date {
        // weekday: 1=Sun, 2=Mon, ... 7=Sat
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2 // Monday
        let base = self
        for i in 0..<7 {
            let d = base.addingDays(i)
            if cal.component(.weekday, from: d) == weekday {
                return d
            }
        }
        return base
    }
    func addingDays(_ n: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: n, to: self)!
    }
}
