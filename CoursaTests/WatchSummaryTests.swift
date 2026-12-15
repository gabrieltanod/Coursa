//
//  WatchSummaryTests.swift
//  CoursaTests
//
//  Step 2: watch → phone summaries decode reliably and apply idempotently.
//

import Foundation
import Testing

@testable import Coursa

@MainActor
struct WatchSummaryTests {

    // MARK: - Helpers

    private func makeDefaults() -> (UserDefaults, String) {
        let name = "coursa.tests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    private func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 7) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = hour
        return Calendar.current.date(from: c)!
    }

    private func plannedRun(_ date: Date) -> ScheduledRun {
        ScheduledRun(
            date: date,
            template: RunTemplate(
                name: "Easy Run", kind: .easy, focus: .base,
                targetDurationSec: 1800, targetDistanceKm: nil,
                targetHRZone: .z2, notes: nil
            )
        )
    }

    private func summary(id: String, start: Date?) -> RunningSummary {
        RunningSummary(
            id: id, totalTime: 1830, totalDistance: 4.2,
            averageHeartRate: 138.6, averagePace: 7.25,
            zoneDuration: [1: 60, 2: 1500, 3: 270, 4: 0, 5: 0],
            startDate: start
        )
    }

    // MARK: - Encode / decode

    @Test
    func encodeThenDecode_roundTripsIncludingStartDate() {
        let s = summary(id: "run-1", start: day(2025, 1, 6))
        let decoded = SyncService.decodeSummary(from: SyncService.encodeSummary(s))
        #expect(decoded == s)
    }

    @Test
    func decode_acceptsLegacyPayloadWithoutStartDate() {
        let legacy: [String: Any] = [
            "id": "run-1",
            "totalTime": NSNumber(value: 1800),
            "totalDistance": "4.0",
            "averageHeartRate": 140.0,
            "averagePace": 7.5,
            "zoneDuration": ["2": 1700.0, "3": NSNumber(value: 100)]
        ]
        let decoded = SyncService.decodeSummary(from: legacy)
        #expect(decoded?.startDate == nil)
        #expect(decoded?.totalDistance == 4.0)
        #expect(decoded?.zoneDuration == [1: 0, 2: 1700, 3: 100, 4: 0, 5: 0])
    }

    @Test
    func decode_rejectsPayloadWithoutID() {
        // Used to invent a random UUID, which could never match a run.
        let payload: [String: Any] = [
            "totalTime": 1800.0, "totalDistance": 4.0,
            "averageHeartRate": 140.0, "averagePace": 7.5
        ]
        #expect(SyncService.decodeSummary(from: payload) == nil)
    }

    // MARK: - PlanSessionStore.apply(summary:)

    @Test
    func apply_marksCompleted_usesWatchStartDate_andConvertsPace() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = UserDefaultsPlanStore(defaults: defaults)
        let run = plannedRun(day(2025, 1, 8))
        store.save(GeneratedPlan(plan: .baseBuilder, runs: [run]))
        let session = PlanSessionStore(planStore: store)

        let actualStart = day(2025, 1, 8, hour: 18)
        session.apply(summary: summary(id: run.id, start: actualStart))

        let saved = store.load()?.runs.first
        #expect(saved?.status == .completed)
        #expect(saved?.date == actualStart)
        #expect(saved?.actual.elapsedSec == 1830)
        #expect(saved?.actual.avgHR == 138)
        #expect(saved?.actual.avgPaceSecPerKm == 435, "7.25 min/km = 435 s/km")
    }

    @Test
    func apply_withoutStartDate_keepsScheduledDate() {
        // A summary arriving days late must not move the run to "now".
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = UserDefaultsPlanStore(defaults: defaults)
        let run = plannedRun(day(2025, 1, 8))
        store.save(GeneratedPlan(plan: .baseBuilder, runs: [run]))
        let session = PlanSessionStore(planStore: store)

        session.apply(summary: summary(id: run.id, start: nil))

        #expect(store.load()?.runs.first?.date == run.date)
    }

    @Test
    func apply_isIdempotent() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = UserDefaultsPlanStore(defaults: defaults)
        let run = plannedRun(day(2025, 1, 8))
        store.save(GeneratedPlan(plan: .baseBuilder, runs: [run]))
        let session = PlanSessionStore(planStore: store)
        let s = summary(id: run.id, start: day(2025, 1, 8, hour: 18))

        session.apply(summary: s)
        let afterFirst = store.load()
        session.apply(summary: s)

        #expect(store.load() == afterFirst)
        #expect(store.load()?.runs.count == 1)
    }

    @Test
    func apply_unknownID_changesNothing() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = UserDefaultsPlanStore(defaults: defaults)
        let plan = GeneratedPlan(plan: .baseBuilder, runs: [plannedRun(day(2025, 1, 8))])
        store.save(plan)
        let session = PlanSessionStore(planStore: store)

        session.apply(summary: summary(id: "nope", start: nil))

        #expect(store.load() == plan)
    }

    @Test
    func watchPaceConversion_handlesBadInput() {
        #expect(PlanSessionStore.secondsPerKm(fromWatchPace: 0) == nil)
        #expect(PlanSessionStore.secondsPerKm(fromWatchPace: .infinity) == nil)
        #expect(PlanSessionStore.secondsPerKm(fromWatchPace: 6) == 360)
    }
}
