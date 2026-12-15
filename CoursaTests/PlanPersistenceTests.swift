//
//  PlanPersistenceTests.swift
//  CoursaTests
//
//  Step 1: one save path + safe decoding.
//  Every test uses its own throwaway UserDefaults suite, never .standard.
//

import Foundation
import Testing

@testable import Coursa

@MainActor
struct PlanPersistenceTests {

    // MARK: - Helpers

    /// Isolated defaults; removed again at the end of each test via `defer`.
    private func makeDefaults() -> (UserDefaults, String) {
        let name = "coursa.tests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    private func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 7) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = hour
        return Calendar.current.date(from: c)!
    }

    private func run(_ date: Date, status: RunStatus = .planned) -> ScheduledRun {
        var r = ScheduledRun(
            date: date,
            template: RunTemplate(
                name: "Easy Run", kind: .easy, focus: .base,
                targetDurationSec: 1800, targetDistanceKm: nil,
                targetHRZone: .z2, notes: nil
            )
        )
        r.status = status
        return r
    }

    // MARK: - UserDefaultsPlanStore

    @Test
    func store_roundTripsPlan() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = UserDefaultsPlanStore(defaults: defaults)

        let plan = GeneratedPlan(plan: .speed, runs: [run(day(2025, 1, 6))])
        store.save(plan)

        #expect(store.load() == plan)
    }

    @Test
    func store_backsUpUndecodableDataInsteadOfLosingIt() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let garbage = Data("{\"plan\":\"not a plan\"}".utf8)
        defaults.set(garbage, forKey: UserDefaultsPlanStore.key)
        let store = UserDefaultsPlanStore(defaults: defaults)

        #expect(store.load() == nil)
        _ = store.load()  // a second failed load must not add a second copy

        let backups = store.undecodableBackupKeys()
        #expect(backups.count == 1)
        #expect(defaults.data(forKey: backups[0]) == garbage)
    }

    // MARK: - PlanSessionStore

    @Test
    func updateRun_persistsToStore() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = UserDefaultsPlanStore(defaults: defaults)
        var r = run(day(2025, 1, 6))
        store.save(GeneratedPlan(plan: .baseBuilder, runs: [r]))

        let session = PlanSessionStore(planStore: store)
        r.status = .completed
        session.updateRun(r)

        // A fresh store reading the same defaults must see the change.
        let reloaded = UserDefaultsPlanStore(defaults: defaults).load()
        #expect(reloaded?.runs.first?.status == .completed)
    }

    @Test
    func bootstrap_withStoredPlan_autoSkipsPastPlannedRunsAndPersists() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = UserDefaultsPlanStore(defaults: defaults)

        let pastPlanned = run(day(2025, 1, 6))
        let pastDone = run(day(2025, 1, 8), status: .completed)
        let todayPlanned = run(day(2025, 1, 10, hour: 6))
        let futurePlanned = run(day(2025, 1, 13))
        store.save(GeneratedPlan(
            plan: .baseBuilder,
            runs: [pastPlanned, pastDone, todayPlanned, futurePlanned]
        ))

        let session = PlanSessionStore(planStore: store)
        session.bootstrapIfNeeded(using: OnboardingData(), now: day(2025, 1, 10, hour: 20))

        let byID = Dictionary(uniqueKeysWithValues:
            (store.load()?.runs ?? []).map { ($0.id, $0.status) })
        #expect(byID[pastPlanned.id] == .skipped)
        #expect(byID[pastDone.id] == .completed)
        #expect(byID[todayPlanned.id] == .planned, "today's run is still doable")
        #expect(byID[futurePlanned.id] == .planned)
        #expect(session.generatedPlan == store.load())
    }

    @Test
    func bootstrap_withoutPlan_generatesFromOnboardingAndPersists() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = UserDefaultsPlanStore(defaults: defaults)

        var onboarding = OnboardingData()
        onboarding.selectedPlan = .baseBuilder
        onboarding.trainingPrefs.selectedDays = [2, 4, 6]
        onboarding.trainingPrefs.daysPerWeek = 3
        onboarding.startDate = day(2025, 1, 6)

        let session = PlanSessionStore(planStore: store)
        session.bootstrapIfNeeded(using: onboarding, now: day(2025, 1, 6, hour: 6))

        #expect(session.generatedPlan != nil)
        #expect(session.generatedPlan == store.load())
        #expect(session.generatedPlan?.runs.isEmpty == false)
    }

    // MARK: - PlanViewModel

    @Test
    func markRun_persistsToStore() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = UserDefaultsPlanStore(defaults: defaults)
        let r = run(day(2025, 1, 6))
        let plan = GeneratedPlan(plan: .baseBuilder, runs: [r])
        store.save(plan)

        let vm = PlanViewModel(data: OnboardingData(), planStore: store)
        vm.generatedPlan = plan
        vm.markRunSkipped(r)

        #expect(store.load()?.runs.first?.status == .skipped)
    }

    // MARK: - GeneratedPlan.autoSkippingPastRuns

    @Test
    func autoSkip_reportsNoChangeWhenNothingIsPast() {
        let plan = GeneratedPlan(plan: .baseBuilder, runs: [run(day(2025, 1, 13))])
        let result = plan.autoSkippingPastRuns(now: day(2025, 1, 10))
        #expect(result.changed == false)
        #expect(result.plan == plan)
    }
}
