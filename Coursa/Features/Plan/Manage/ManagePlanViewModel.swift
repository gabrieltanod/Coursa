//
//  ManagePlanViewModel.swift
//  Coursa
//
//  Created by Gabriel Tanod on 11/11/25.
//
//  Summary
//  -------
//  Glue between persistence, PlanMapper, and the Manage Plan UI.
//  Handles "schedule day" changes while preserving history.
//
//  Responsibilities
//  ----------------
//  - Load/save plan via PlanStore (UserDefaults for v1).
//  - Track user edits (goal, days).
//  - On save: regenerate future sessions only (preserve past).
//  - Never mutates completed/skipped sessions.
//

import Combine
import Foundation

final class ManagePlanViewModel: ObservableObject {
    @Published private(set) var original: GeneratedPlan
    @Published var plan: Plan
    @Published var selectedDays: Set<Int>
    
    private let store: PlanStore
    private weak var planSession: PlanSessionStore?
    private let loadOnboarding: () -> OnboardingData?
    private let saveOnboarding: (OnboardingData) -> Void
    private var originalDays: Set<Int>

    init(
        store: PlanStore,
        planSession: PlanSessionStore? = nil,
        loadOnboarding: @escaping () -> OnboardingData? = { OnboardingStore.load() },
        saveOnboarding: @escaping (OnboardingData) -> Void = { OnboardingStore.save($0) }
    ) {
        self.store = store
        self.planSession = planSession
        self.loadOnboarding = loadOnboarding
        self.saveOnboarding = saveOnboarding
        let onboarding = loadOnboarding()
        // No stored plan (shouldn't happen, but used to crash): start from an
        // empty plan; saving then generates one from onboarding.
        let loaded = store.load()
            ?? GeneratedPlan(plan: onboarding?.selectedPlan ?? onboarding?.recommendedPlan ?? .baseBuilder, runs: [])
        self.original = loaded
        self.plan = loaded.plan
        // The days the user chose, else the days the plan actually uses.
        let days: Set<Int>
        if let chosen = onboarding?.trainingPrefs.selectedDays, !chosen.isEmpty {
            days = chosen
        } else {
            days = PlanMapper.inferSelectedDays(from: loaded)
        }
        self.originalDays = days
        self.selectedDays = days
    }

    var hasChanges: Bool {
        plan != original.plan || selectedDays != originalDays
    }

    func saveChanges() {
        guard hasChanges, !selectedDays.isEmpty else { return }
        let original = store.load() ?? self.original

        #if DEBUG
            print("===== ENGINE DEBUG: Before schedule change =====")
            original.debugPrint(label: "Original (before Manage Plan)")
        #endif

        // Keep onboarding in sync: adaptation and later regenerations read
        // the training days from it.
        var onboarding = loadOnboarding() ?? OnboardingData()
        onboarding.trainingPrefs.selectedDays = selectedDays
        onboarding.trainingPrefs.daysPerWeek = selectedDays.count
        onboarding.selectedPlan = plan
        saveOnboarding(onboarding)

        let updated: GeneratedPlan
        if original.runs.isEmpty {
            var fresh = onboarding
            fresh.startDate = Date()
            updated = PlanMapper.generatePlan(from: fresh) ?? original
        } else {
            updated = PlanMapper.regeneratePlan(
                existing: original,
                newPlan: plan,
                newSelectedDays: selectedDays
            )
        }

        store.save(updated)
        self.original = updated
        self.originalDays = selectedDays
        
        // Notify PlanSessionStore to reload so HomeView updates
        planSession?.reloadFromStore()

        #if DEBUG
            print("===== ENGINE DEBUG: After schedule change =====")
            updated.debugPrint(label: "Updated (after Manage Plan)")
        #endif
    }
}
