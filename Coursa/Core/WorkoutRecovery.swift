//
//  WorkoutRecovery.swift
//  Coursa
//
//  Summary
//  -------
//  Safety net for lost watch summaries: the watch tags every HealthKit
//  workout with the plan's run id ("CoursaRunID"). When the app becomes
//  active, workouts from the last two weeks whose run is still not completed
//  are turned into a RunningSummary and applied like a watch summary.
//
//  Zone time is rebuilt from the workout's heart-rate samples with the same
//  zones the watch uses (% of max HR: <60, <70, <80, <90, ≥90).
//

import Foundation
import HealthKit

enum WorkoutRecovery {
    static let runIDMetadataKey = "CoursaRunID"
    static let lookbackDays = 14
    /// A gap between HR samples longer than this isn't counted as zone time.
    static let maxSampleGap: TimeInterval = 30

    // MARK: - Pure logic (unit tested)

    static func zone(forHeartRate bpm: Double, maxHR: Double) -> Int {
        guard maxHR > 0 else { return 1 }
        let pct = bpm / maxHR * 100
        switch pct {
        case ..<60: return 1
        case ..<70: return 2
        case ..<80: return 3
        case ..<90: return 4
        default: return 5
        }
    }

    /// Seconds per zone; each sample counts until the next one (gaps capped).
    static func zoneDurations(samples: [(date: Date, bpm: Double)], maxHR: Double) -> [Int: Double] {
        var zones: [Int: Double] = [1: 0, 2: 0, 3: 0, 4: 0, 5: 0]
        let sorted = samples.sorted { $0.date < $1.date }
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            let dt = b.date.timeIntervalSince(a.date)
            guard dt > 0, dt <= maxSampleGap else { continue }
            zones[zone(forHeartRate: a.bpm, maxHR: maxHR), default: 0] += dt
        }
        return zones
    }

    static func summary(
        runID: String, start: Date, duration: TimeInterval, distanceKm: Double,
        heartRates: [(date: Date, bpm: Double)], maxHR: Double
    ) -> RunningSummary {
        let avgHR = heartRates.isEmpty ? 0 : heartRates.map(\.bpm).reduce(0, +) / Double(heartRates.count)
        // The watch reports pace in minutes per km.
        let pace = distanceKm > 0 ? (duration / 60) / distanceKm : 0
        return RunningSummary(
            id: runID, totalTime: duration, totalDistance: distanceKm,
            averageHeartRate: avgHR, averagePace: pace,
            zoneDuration: zoneDurations(samples: heartRates, maxHR: maxHR),
            startDate: start
        )
    }

    /// Run ids that still need a summary.
    static func missingRunIDs(in plan: GeneratedPlan) -> Set<String> {
        Set(plan.runs.filter { $0.status != .completed }.map(\.id))
    }

    // MARK: - HealthKit

    /// Looks for Coursa workouts whose run is still open and applies them.
    @MainActor
    static func recoverMissedRuns(
        planSession: PlanSessionStore,
        healthStore: HKHealthStore = HealthKitManager.shared.healthStore,
        now: Date = Date()
    ) async {
        guard HKHealthStore.isHealthDataAvailable(),
              let plan = planSession.generatedPlan
        else { return }
        await requestWorkoutReadOnce()
        let open = missingRunIDs(in: plan)
        guard !open.isEmpty else { return }

        let since = Calendar.current.date(byAdding: .day, value: -lookbackDays, to: now)!
        let workouts = await fetchTaggedWorkouts(since: since, healthStore: healthStore)
        let maxHR = TRIMP.maxHeartRate(fromAge: OnboardingStore.load()?.personalInfo.age ?? 0)

        for workout in workouts {
            guard let runID = workout.metadata?[runIDMetadataKey] as? String, open.contains(runID) else { continue }
            let distanceKm = workout.statistics(for: HKQuantityType(.distanceWalkingRunning))?
                .sumQuantity()?.doubleValue(for: .meterUnit(with: .kilo)) ?? 0
            let hr = await fetchHeartRates(for: workout, healthStore: healthStore)
            let summary = summary(
                runID: runID, start: workout.startDate, duration: workout.duration,
                distanceKm: distanceKm, heartRates: hr, maxHR: maxHR
            )
            print("[WorkoutRecovery] Recovered run \(runID) from HealthKit")
            planSession.apply(summary: summary)
        }
    }

    /// Users who connected Health before this version never granted
    /// workout read access. Ask once (iOS only shows the sheet for the new
    /// type); never for someone who hasn't connected Health at all.
    @MainActor
    private static func requestWorkoutReadOnce(defaults: UserDefaults = .standard) async {
        let key = "coursa.healthkit.workoutReadRequested"
        guard !defaults.bool(forKey: key), HealthKitManager.shared.isAuthorized() else { return }
        defaults.set(true, forKey: key)
        await withCheckedContinuation { cont in
            HealthKitManager.shared.requestAuthorization { _, _ in cont.resume() }
        }
    }

    private static func fetchTaggedWorkouts(since: Date, healthStore: HKHealthStore) async -> [HKWorkout] {
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: since, end: nil),
            HKQuery.predicateForWorkouts(with: .running),
            HKQuery.predicateForObjects(withMetadataKey: runIDMetadataKey),
        ])
        return await withCheckedContinuation { cont in
            let query = HKSampleQuery(
                sampleType: .workoutType(), predicate: predicate, limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, _ in
                cont.resume(returning: (samples as? [HKWorkout]) ?? [])
            }
            healthStore.execute(query)
        }
    }

    private static func fetchHeartRates(for workout: HKWorkout, healthStore: HKHealthStore) async -> [(date: Date, bpm: Double)] {
        let predicate = HKQuery.predicateForSamples(withStart: workout.startDate, end: workout.endDate)
        return await withCheckedContinuation { cont in
            let query = HKSampleQuery(
                sampleType: HKQuantityType(.heartRate), predicate: predicate, limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, _ in
                let unit = HKUnit.count().unitDivided(by: .minute())
                let values = (samples as? [HKQuantitySample] ?? []).map {
                    (date: $0.startDate, bpm: $0.quantity.doubleValue(for: unit))
                }
                cont.resume(returning: values)
            }
            healthStore.execute(query)
        }
    }
}
