// ABSTRACT: Ini data models for personalization

import Foundation

// MARK: - Goal Enum
enum Goal: String, CaseIterable, Identifiable, Codable {
    case runConsistently = "🏃🏿‍♂️ General Training"
    case improveEndurance = "🧡 Endurance"
    case improveSpeed = "💨 Speed"
    case halfMarathon = "🏁 Half Marathon"
    
    var id: String { rawValue }
}

// MARK: - Personal Info
struct PersonalInfo: Codable, Hashable {
    var age: Int = 0
    var gender: String = ""
    var weightKg: Double = 0.0
    var heightCm: Double = 0.0
}

// MARK: - Training Preferences
struct TrainingPrefs: Codable, Hashable {
    var daysPerWeek: Int = 2
    var selectedDays: Set<Int> = [] // Weekday indices (1-7, Sunday = 1)
}

// MARK: - Personal Best
struct PersonalBest: Codable, Hashable {
    var distanceKm: Double = 0.0
    var durationSeconds: Int = 0 // Total seconds from hh:mm:ss
    
    var durationText: String {
        let hours = durationSeconds / 3600
        let minutes = (durationSeconds % 3600) / 60
        let seconds = durationSeconds % 60
        return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
    }
}



// MARK: - Onboarding Data
struct OnboardingData: Codable, Hashable {
    var goal: Goal?
    var personalInfo = PersonalInfo()
    var trainingPrefs = TrainingPrefs()
    var personalBest = PersonalBest()
    var recommendedPlan: Plan?
    var selectedPlan: Plan?
    var startDate = Date()
    /// Max heart rate the user entered (e.g. from a lab or race test).
    /// When set it replaces the 220 − age estimate everywhere. Optional so
    /// data saved before this field still decodes.
    var maxHROverride: Int? = nil
    
    var isComplete: Bool {
        return goal != nil &&
               personalInfo.age > 0 &&
               !personalInfo.gender.isEmpty &&
               personalInfo.weightKg > 0 &&
               personalInfo.heightCm > 0 &&
               trainingPrefs.daysPerWeek >= 2 &&
               !trainingPrefs.selectedDays.isEmpty &&
               selectedPlan != nil
    }
}

// MARK: - Onboarding Steps
enum OnboardingStep: String, CaseIterable {
    case personalInfo = "Personal Info"
    case whichDays = "Which Days"
    case goal = "Goal"
    case personalBest = "Personal Best"
    case chooseStartDate = "Choose Start Date"
    
    var title: String { rawValue }
}

extension OnboardingStep {
    var usesProgress: Bool {
        switch self {
        case .whichDays, .goal, .personalInfo, .personalBest, .chooseStartDate:
            return true
        default:
            return false
        }
    }
}
