//
//  CoursaWatch_Watch_AppTests.swift
//  CoursaWatch Watch AppTests
//
//  Created by Gabriel Tanod on 23/10/25.
//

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
}
