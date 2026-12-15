//
//  PlanDistanceTests.swift
//  CoursaTests
//
//  Planned run distances follow the plan: duration ÷ the runner's Zone 2
//  pace, instead of a fixed 5 km / 10 km.
//

import Foundation
import Testing

@testable import Coursa

@MainActor
struct PlanDistanceTests {

    private func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 7) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = hour
        return Calendar.current.date(from: c)!
    }

    private func run(
        _ kind: RunKind, minutes: Int, date: Date,
        status: RunStatus = .planned, distanceKm: Double? = nil
    ) -> ScheduledRun {
        var r = ScheduledRun(
            date: date,
            template: RunTemplate(
                name: kind.rawValue, kind: kind, focus: .base,
                targetDurationSec: minutes * 60, targetDistanceKm: distanceKm,
                targetHRZone: kind.isEasyEffort ? .z2 : .z4, notes: nil
            )
        )
        r.status = status
        return r
    }

    /// A completed run at `paceSecPerKm` with 80% of time in Zone 2.
    private func goodZ2Run(date: Date, km: Double, paceSecPerKm: Int) -> ScheduledRun {
        var r = run(.easy, minutes: 30, date: date, status: .completed)
        let elapsed = Int(Double(paceSecPerKm) * km)
        r.actual.distanceKm = km
        r.actual.elapsedSec = elapsed
        r.actual.zoneDuration = [2: Double(elapsed) * 0.8]
        return r
    }

    // MARK: - Estimate

    @Test(arguments: [
        (30, 450.0, 4.0),   // 30 min at 7:30/km
        (60, 450.0, 8.0),
        (45, 360.0, 7.5),   // 45 min at 6:00/km
        (37, 410.0, 5.4),   // rounded to 0.1 km
    ])
    func estimate_isDurationOverPace(minutes: Int, pace: Double, expectedKm: Double) {
        #expect(RunTemplate.estimatedDistanceKm(durationSec: minutes * 60, paceSecPerKm: pace) == expectedKm)
    }

    @Test
    func estimate_isNilWithoutDuration() {
        #expect(RunTemplate.estimatedDistanceKm(durationSec: nil, paceSecPerKm: 450) == nil)
        #expect(RunTemplate.estimatedDistanceKm(durationSec: 1800, paceSecPerKm: 0) == nil)
    }

    // MARK: - Generation

    @Test(arguments: Plan.allCases)
    func generatedRuns_haveDistancesMatchingTheirDuration(plan: Plan) throws {
        var o = OnboardingData()
        o.selectedPlan = plan
        o.trainingPrefs.selectedDays = [2, 4, 6, 7, 1]
        o.trainingPrefs.daysPerWeek = 5
        o.startDate = day(2025, 1, 6)
        let generated = try #require(PlanMapper.generatePlan(from: o))

        for r in generated.runs {
            if r.template.kind.isEasyEffort {
                let expected = RunTemplate.estimatedDistanceKm(
                    durationSec: r.template.targetDurationSec, paceSecPerKm: 450)
                #expect(r.template.targetDistanceKm == expected, "\(r.title) \(r.subtitle)")
            } else {
                #expect(r.template.targetDistanceKm == nil, "tempo/intervals: no distance target")
            }
        }
        // The old fixed values are gone: a 60-min long run at 7:30/km is 8 km, not 10.
        if let long = generated.runs.first(where: { $0.template.kind == .long }),
           long.template.targetDurationSec == 3600 {
            #expect(long.template.targetDistanceKm == 8.0)
        }
    }

    @Test
    func weeklyPlanner_setsDistancesWhenGivenAPace() {
        let week = WeeklyPlanner.zone2Week(
            weekStart: day(2025, 1, 6, hour: 0), selectedDays: [2, 4, 6],
            frequency: 3, totalZ2Minutes: 150, paceSecPerKm: 360
        )
        for r in week {
            #expect(r.template.targetDistanceKm != nil)
            #expect(r.template.targetDistanceKm == RunTemplate.estimatedDistanceKm(
                durationSec: r.template.targetDurationSec, paceSecPerKm: 360))
        }
        // 150 min at 6:00/km ≈ 25 km across the week
        let total = week.compactMap(\.template.targetDistanceKm).reduce(0, +)
        #expect(abs(total - 25) < 0.3)
    }

    // MARK: - Refresh as pace changes

    @Test
    func refresh_updatesOnlyPlannedEasyRuns() {
        let oldEasy = run(.easy, minutes: 30, date: day(2025, 1, 13), distanceKm: 5)  // legacy fixed value
        let tempo = run(.tempo, minutes: 30, date: day(2025, 1, 14))
        let done = run(.easy, minutes: 30, date: day(2025, 1, 6), status: .completed, distanceKm: 5)
        let plan = GeneratedPlan(plan: .speed, runs: [done, oldEasy, tempo])

        let result = plan.refreshingEstimatedDistances(paceSecPerKm: 450)

        #expect(result.changed)
        let byID = Dictionary(uniqueKeysWithValues: result.plan.runs.map { ($0.id, $0.template.targetDistanceKm) })
        #expect(byID[oldEasy.id] == 4.0)
        #expect(byID[tempo.id] == .some(nil))
        #expect(byID[done.id] == 5, "completed runs keep their history")
        #expect(result.plan.refreshingEstimatedDistances(paceSecPerKm: 450).changed == false)
    }

    @Test
    func completingFasterRuns_updatesUpcomingDistances() {
        let name = "coursa.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = UserDefaultsPlanStore(defaults: defaults)

        // History: two good Zone 2 runs at 6:00/km → recommended 6:10 (370 s/km)
        let history = [
            goodZ2Run(date: day(2025, 1, 6), km: 5, paceSecPerKm: 360),
            goodZ2Run(date: day(2025, 1, 8), km: 5, paceSecPerKm: 360),
        ]
        let next = run(.easy, minutes: 37, date: day(2025, 1, 10), distanceKm: 5)
        let watchRun = run(.long, minutes: 60, date: day(2025, 1, 9))
        store.save(GeneratedPlan(plan: .baseBuilder, runs: history + [watchRun, next]))
        let session = PlanSessionStore(planStore: store)

        session.apply(summary: RunningSummary(
            id: watchRun.id, totalTime: 3600, totalDistance: 10,
            averageHeartRate: 135, averagePace: 6,
            zoneDuration: [2: 3000], startDate: day(2025, 1, 9)
        ))

        let saved = store.load()?.runs.first { $0.id == next.id }
        // 37 min / 370 s/km = 6.0 km
        #expect(saved?.template.targetDistanceKm == 6.0)
    }
}
