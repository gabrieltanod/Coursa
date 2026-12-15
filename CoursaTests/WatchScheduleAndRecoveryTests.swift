//
//  WatchScheduleAndRecoveryTests.swift
//  CoursaTests
//
//  Step 9: upcoming runs sent to the watch (C9) and rebuilding a lost
//  summary from a HealthKit workout (C11).
//

import Foundation
import Testing

@testable import Coursa

private let cal = Calendar.current

private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date {
    cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
}

private func plan(_ id: String, _ date: Date, _ kind: RunKind = .easy) -> RunningPlan {
    RunningPlan(id: id, date: date, name: "Run \(id)", kind: kind, targetDuration: 1800, targetHRZone: .z2)
}

struct WatchScheduleTests {

    let now = at(2025, 1, 8, 9)  // Wednesday morning

    @Test
    func payload_roundTrips() throws {
        let runs = [plan("a", at(2025, 1, 8)), plan("b", at(2025, 1, 10), .tempo)]
        let sentAt = at(2025, 1, 8, 8)
        let payload = try #require(WatchSchedule.encode(runs, sentAt: sentAt))
        let decoded = try #require(WatchSchedule.decode(payload))
        #expect(decoded.runs == runs)
        #expect(decoded.sentAt == sentAt)
        // a normal plan message is not a schedule
        #expect(WatchSchedule.decode(["name": "Easy Run", "date": now]) == nil)
    }

    @Test
    func today_isTheScheduledRunForToday() {
        let schedule = [plan("mon", at(2025, 1, 6)), plan("wed", at(2025, 1, 8)), plan("fri", at(2025, 1, 10))]
        #expect(WatchSchedule.todayPlan(direct: nil, schedule: schedule, completed: [], now: now)?.id == "wed")
        // done on the watch → no longer today's run
        #expect(WatchSchedule.todayPlan(direct: nil, schedule: schedule, completed: ["wed"], now: now) == nil)
        #expect(WatchSchedule.upcoming(schedule: schedule, completed: [], excluding: "wed", now: now).map(\.id) == ["fri"])
    }

    @Test
    func directPlanFromThePhone_winsForToday_butNotOldOnes() {
        let schedule = [plan("wed", at(2025, 1, 8))]
        let sentToday = plan("wed-moved", at(2025, 1, 8, 7))
        #expect(WatchSchedule.todayPlan(direct: sentToday, schedule: schedule, completed: [], now: now)?.id == "wed-moved")
        let stale = plan("last-week", at(2025, 1, 1))
        #expect(WatchSchedule.todayPlan(direct: stale, schedule: schedule, completed: [], now: now)?.id == "wed")
        // a future run opened on the phone shows when nothing is due today
        let future = plan("sat", at(2025, 1, 11))
        #expect(WatchSchedule.todayPlan(direct: future, schedule: [], completed: [], now: now)?.id == "sat")
    }

    @Test
    func scheduleRuns_arePlannedFutureRunsWithPaceAndMaxHR() throws {
        var o = OnboardingData()
        o.selectedPlan = .speed
        o.trainingPrefs.selectedDays = [2, 4, 6, 7]
        o.trainingPrefs.daysPerWeek = 4
        o.startDate = at(2025, 1, 6)
        o.personalInfo.age = 30
        var generated = try #require(PlanMapper.generatePlan(from: o))
        generated.runs[0].status = .completed   // Monday done

        let runs = SyncService.scheduleRuns(from: generated, onboarding: o, now: at(2025, 1, 6, 12), limit: 5)
        #expect(runs.count == 5)
        #expect(!runs.contains { $0.id == generated.runs[0].id }, "completed runs aren't sent")
        #expect(runs == runs.sorted { $0.date < $1.date })
        #expect(runs.allSatisfy { $0.userMaxHR == 190 && $0.recPace?.hasSuffix("/km") == true })
        #expect(runs.contains { $0.kind == .tempo || $0.kind == .intervals }, "quality runs carry their kind")
    }
}

struct WorkoutRecoveryTests {

    @Test(arguments: [(100.0, 1), (125.0, 2), (145.0, 3), (165.0, 4), (180.0, 5)])
    func zones_matchTheWatch(bpm: Double, zone: Int) {
        #expect(WorkoutRecovery.zone(forHeartRate: bpm, maxHR: 190) == zone)
    }

    @Test
    func zoneDurations_countUntilNextSample_andSkipGaps() {
        let t0 = at(2025, 1, 8, 7)
        let samples: [(date: Date, bpm: Double)] = [
            (t0, 125),                                 // Z2 for 10 s
            (t0.addingTimeInterval(10), 145),          // Z3 for 5 s
            (t0.addingTimeInterval(15), 125),          // then a 5 min gap (paused) → not counted
            (t0.addingTimeInterval(315), 125),
        ]
        let zones = WorkoutRecovery.zoneDurations(samples: samples, maxHR: 190)
        #expect(zones[2] == 10)
        #expect(zones[3] == 5)
        #expect(zones.values.reduce(0, +) == 15)
    }

    @Test
    func summary_isShapedLikeAWatchSummary() {
        let start = at(2025, 1, 8, 7)
        let hr: [(date: Date, bpm: Double)] = (0..<10).map { (start.addingTimeInterval(Double($0) * 5), 130) }
        let s = WorkoutRecovery.summary(runID: "r1", start: start, duration: 1800, distanceKm: 4, heartRates: hr, maxHR: 190)
        #expect(s.id == "r1")
        #expect(s.averageHeartRate == 130)
        #expect(s.averagePace == 7.5, "minutes per km, like the watch")
        #expect(s.startDate == start)
        #expect(PlanSessionStore.secondsPerKm(fromWatchPace: s.averagePace) == 450)
    }

    @Test
    func onlyOpenRunsAreRecovered() {
        var done = ScheduledRun(date: at(2025, 1, 6), template: WeeklyPlanner.template(for: .easy, minutes: 30))
        done.status = .completed
        var skipped = ScheduledRun(date: at(2025, 1, 7), template: WeeklyPlanner.template(for: .easy, minutes: 30))
        skipped.status = .skipped
        let planned = ScheduledRun(date: at(2025, 1, 8), template: WeeklyPlanner.template(for: .long, minutes: 60))
        let p = GeneratedPlan(plan: .baseBuilder, runs: [done, skipped, planned])
        #expect(WorkoutRecovery.missingRunIDs(in: p) == [skipped.id, planned.id])
    }
}
