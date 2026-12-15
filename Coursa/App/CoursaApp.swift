//
//  CoursaApp.swift
//  Coursa
//
//  Created by Gabriel Tanod on 13/10/25.
//

import Combine
import SwiftUI

@main
struct CoursaApp: App {
    
    @StateObject private var router: AppRouter
    @StateObject private var planSession: PlanSessionStore
    
    // Watch Connectivity
    @StateObject private var syncService = SyncService.shared
    @StateObject private var planManager: PlanManager
    @Environment(\.scenePhase) private var scenePhase
    
    
    init() {
        let router = AppRouter()
        let planSession = PlanSessionStore()
        let planManager = PlanManager.shared
        // Use the one shared SyncService. Creating a second instance here made
        // two objects compete to be WCSession's delegate; whichever was set
        // last received watch summaries, so it only worked by accident.
        let syncService = SyncService.shared
        syncService.attach(planSession: planSession)
        
        _router = StateObject(wrappedValue: router)
        _planSession = StateObject(wrappedValue: planSession)
        _planManager = StateObject(wrappedValue: planManager)
        _syncService = StateObject(wrappedValue: syncService)
        
        // Wire dependencies so everyone shares the same instances
        planManager.syncService = syncService
        planManager.planSession = planSession
    }
    
    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environmentObject(router)
                .environmentObject(planManager)
                .environmentObject(syncService)
                .environmentObject(planSession)
                .preferredColorScheme(.dark)
                .onAppear {
                    print("📱 App: Attaching PlanSessionStore to SyncService")
                    SyncService.shared.attach(planSession: planSession)
                }
                .onReceive(planSession.$generatedPlan.debounce(for: .seconds(1), scheduler: RunLoop.main)) { plan in
                    // Run-day reminders follow the plan.
                    Task { await RunReminders.reschedule(plan: plan) }
                }
                .onChange(of: scenePhase) { phase in
                    // Complete runs whose watch summary got lost, from Health.
                    guard phase == .active else { return }
                    Task { await WorkoutRecovery.recoverMissedRuns(planSession: planSession) }
                }
        }
    }
}
