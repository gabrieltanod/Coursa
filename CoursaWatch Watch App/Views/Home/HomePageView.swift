//
//  HomePageView.swift
//  WatchTestCoursa Watch App
//
//  Created by Chairal Octavyanz on 26/10/25.
//

import SwiftUI
import Combine

enum NavigationRoute: Hashable {
    case workoutDetail(RunningPlan)
}

enum AppState {
    case planning
    case running
    case summary
}

struct HomePageView: View {
    @State private var navPath = NavigationPath()
    @State private var appState: AppState = .planning
    @EnvironmentObject private var workoutManager: WorkoutManager
    @State private var finalRunningSummary: RunningSummary?
    
    @EnvironmentObject var syncService: SyncService
    
    var body: some View {
        Group {
            switch appState {
                
            case .planning:
                NavigationStack(path: $navPath) {
                    ScrollView {
                        VStack(alignment: .leading) {
                            // Debug indicator for session state
                            Text("Coursa")
                                .foregroundColor(syncService.isSessionActivated ? .green : .orange)
                                .font(.system(size: 17, weight: .semibold))
                                .padding(.bottom, 8)
                            
                            Text("TODAY PLAN")
                                .font(.custom("Helvetica Neue", size: 13))
                                .padding(.bottom, 4)
                            
                            if let plan = syncService.todayPlan {
                                NavigationLink(value: NavigationRoute.workoutDetail(plan)) {
                                    PlanCardView(plan: plan)
                                }
                                .buttonStyle(.plain)
                            } else if !syncService.schedule.isEmpty {
                                // The phone sent a schedule and nothing is due today.
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Rest day")
                                        .font(.helveticaNeue(size: 17, weight: .bold))
                                        .foregroundColor(Color("primary"))
                                    Text("Recovery is training too.")
                                        .font(.footnote)
                                        .foregroundColor(.gray)
                                }
                                .padding(.bottom, 8)
                            } else {
                                Text("No running plan available")
                                    .font(.footnote)
                                    .foregroundColor(.gray)
                            }
                            
                            VStack(alignment: .leading, spacing: 4) {
                                Text("UPCOMING PLAN")
                                    .font(.custom("Helvetica Neue", size: 13))
                                    .padding(.bottom, 4)

                                if syncService.upcomingPlans.isEmpty {
                                    Text("Open Coursa on your iPhone to sync your plan")
                                        .font(.footnote)
                                        .foregroundColor(.gray)
                                } else {
                                    ForEach(syncService.upcomingPlans) { upcoming in
                                        NavigationLink(value: NavigationRoute.workoutDetail(upcoming)) {
                                            PlanCardView(plan: upcoming)
                                                .opacity(0.85)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .padding(.bottom, 40)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 15)
                    .ignoresSafeArea(edges: .bottom)
                    .navigationDestination(for: NavigationRoute.self) { route in
                        switch route {
                        case .workoutDetail(let plan):
                            PlanDetailsPageView(
                                plan: plan,
                                appState: $appState
                            )
                        }
                    }
                }
                .background(Color("app"))
                .ignoresSafeArea()
                
            case .running:
                RunningSessionView(
                    appState: $appState,
                    finalSummaryData: $finalRunningSummary
                )
                .transition(.opacity)
                
            case .summary:
                if let summaryData = finalRunningSummary {
                    
                    let bestPlan = syncService.plan ?? workoutManager.currentPlan
                    
                    SummaryPageView(
                        appState: $appState,
                        viewModel: SummaryPageViewModel(summary: summaryData, currentPlan: bestPlan),
                        workoutManager: workoutManager
                    )
                } else {
                    Text("Error: No Summary Data")
                        .foregroundColor(.red)
                }
            }
        }
        .environmentObject(workoutManager)
        .onAppear {
            workoutManager.requestAuthorization()
            workoutManager.syncService = syncService
        }
        .onReceive(syncService.$plan) { newPlan in
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("OpenPlanDetails"))) { notification in
            if let planId = notification.userInfo?["planId"] as? String,
               let plan = syncService.plan,
               plan.id == planId {
                print("watchOS: Received OpenPlanDetails command for plan: \(plan.name)")
                // Navigate to plan details
                navPath.append(NavigationRoute.workoutDetail(plan))
            }
        }
    }
}
