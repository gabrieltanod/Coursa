//
//  CoursaWatchApp.swift
//  CoursaWatch Watch App
//
//  Created by Gabriel Tanod on 23/10/25.
//
import SwiftUI
import WatchKit

/// Only job: watchOS relaunches the app after it crashed (or was killed)
/// during a workout and calls this, so the running workout isn't lost.
final class CoursaWatchAppDelegate: NSObject, WKApplicationDelegate {
    func handleActiveWorkoutRecovery() {
        WorkoutManager.shared.recoverActiveWorkout()
    }

    func applicationDidFinishLaunching() {
        // Also covers a relaunch the system didn't route through the hook.
        if WorkoutManager.loadSnapshot() != nil {
            WorkoutManager.shared.recoverActiveWorkout()
        }
    }
}

@main
struct CoursaWatch_Watch_AppApp: App {
    @WKApplicationDelegateAdaptor(CoursaWatchAppDelegate.self) private var appDelegate
    @StateObject private var syncService = SyncService.shared
    @StateObject private var workoutManager = WorkoutManager.shared
    
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(syncService)
                .environmentObject(workoutManager)
        }
    }
}
