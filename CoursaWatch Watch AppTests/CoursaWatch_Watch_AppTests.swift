//
//  CoursaWatch_Watch_AppTests.swift
//  CoursaWatch Watch AppTests
//
//  Created by Gabriel Tanod on 23/10/25.
//

import Foundation
import Testing
@testable import CoursaWatch_Watch_App

@MainActor
struct CoursaWatch_Watch_AppTests {

    @Test
    func resetMetricsForNewWorkout_clearsLeftoversButKeepsRunID() {
        let manager = WorkoutManager()
        // Simulate state left behind by a previous run
        manager.currentRunId = "planned-run-id"
        manager.zoneDurationTracker = [1: 120, 2: 1500, 3: 300, 4: 0, 5: 0]
        manager.averageHeartRate = 151
        manager.averagePace = 6.8
        manager.distance = 5.1
        manager.heartRate = 160
        manager.currentZone = 3

        manager.resetMetricsForNewWorkout()

        #expect(manager.zoneDurationTracker == [1: 0, 2: 0, 3: 0, 4: 0, 5: 0])
        #expect(manager.averageHeartRate == 0)
        #expect(manager.averagePace == 0)
        #expect(manager.distance == 0)
        #expect(manager.heartRate == 0)
        #expect(manager.currentZone == 1)
        #expect(manager.currentRunId == "planned-run-id", "run id comes from the plan; must survive")
    }

    @Test(arguments: [
        (HRZone?.none, 3, true),       // unknown run → Zone 2 ceiling
        (HRZone.z2, 2, false),
        (HRZone.z2, 3, true),
        (HRZone.z3, 3, false),         // tempo in Zone 3: no alert
        (HRZone.z4, 4, false),         // intervals in Zone 4: no alert
        (HRZone.z4, 5, true),
    ])
    func zoneAlerts_followTheRunsTargetZone(target: HRZone?, zone: Int, alerts: Bool) {
        let ceiling = WorkoutManager.zoneCeiling(for: target)
        #expect(WorkoutManager.isAboveTarget(zone: zone, ceiling: ceiling) == alerts)
    }

    @Test
    func targetZoneCeiling_usesTheCurrentPlan() {
        let manager = WorkoutManager()
        manager.currentPlan = RunningPlan(date: Date(), name: "Tempo Run", kind: .tempo, targetHRZone: .z3)
        #expect(manager.targetZoneCeiling == 3)
        manager.resetMetricsForNewWorkout()
        #expect(manager.isAboveTargetZone == false)
    }

    @Test
    func activeWorkoutSnapshot_roundTrips_andClears() throws {
        let defaults = UserDefaults(suiteName: "coursa.watch.tests.\(UUID().uuidString)")!
        let snapshot = WorkoutManager.ActiveWorkoutSnapshot(
            runID: "run-1",
            plan: RunningPlan(date: Date(timeIntervalSince1970: 0), name: "Long Run", kind: .long, targetHRZone: .z2),
            zones: [1: 10, 2: 1200, 3: 30, 4: 0, 5: 0],
            startDate: Date(timeIntervalSince1970: 100)
        )
        defaults.set(try JSONEncoder().encode(snapshot), forKey: "coursa.watch.activeWorkout")
        #expect(WorkoutManager.loadSnapshot(defaults: defaults) == snapshot)
        WorkoutManager.clearSnapshot(defaults: defaults)
        #expect(WorkoutManager.loadSnapshot(defaults: defaults) == nil)
    }

    @Test
    func pauseAndResume_needARunningWorkout() {
        let manager = WorkoutManager()
        manager.pauseWorkout()
        #expect(manager.isPaused == false, "nothing to pause")
        manager.isRunning = true
        manager.pauseWorkout()
        #expect(manager.isPaused)
        #expect(manager.isAboveTargetZone == false, "no zone alert while paused")
        manager.resumeWorkout()
        #expect(manager.isPaused == false)
    }
}
