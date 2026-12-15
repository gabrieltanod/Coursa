import SwiftUI

/// Onboarding: what the runner is training for. Picks the plan type
/// (General Training / Endurance / Speed / Half Marathon).
struct GoalsStepView: View {
    let onGoalSelected: (Goal) -> Void

    @State private var selected: Goal?

    private func plan(for goal: Goal) -> Plan {
        switch goal {
        case .runConsistently: return .baseBuilder
        case .improveEndurance: return .endurance
        case .improveSpeed: return .speed
        case .halfMarathon: return .halfMarathonPrep
        }
    }

    private func split(_ goal: Goal) -> (emoji: String, name: String) {
        let parts = goal.rawValue.split(separator: " ", maxSplits: 1)
        return parts.count == 2 ? (String(parts[0]), String(parts[1])) : ("🏃", goal.rawValue)
    }

    var body: some View {
        VStack {
            VStack(alignment: .leading) {
                OnboardingHeaderQuestion(
                    question: "What are you training for?",
                    caption: "Coursa shapes your weeks around it. You can switch goals when a plan ends."
                )
                .padding(.bottom, 20)

                LazyVStack(spacing: 12) {
                    ForEach(Goal.allCases) { goal in
                        let parts = split(goal)
                        let isSelected = selected == goal
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(.easeInOut(duration: 0.15)) { selected = goal }
                        } label: {
                            HStack(spacing: 14) {
                                Text(parts.emoji)
                                    .font(.system(size: 24))
                                    .frame(width: 44, height: 44)
                                    .background(Circle().fill(Color.white.opacity(0.08)))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(parts.name)
                                        .font(.custom("Helvetica Neue", size: 17))
                                        .fontWeight(.medium)
                                        .foregroundColor(Color("white-500"))
                                    Text(plan(for: goal).pitch)
                                        .font(.custom("Helvetica Neue", size: 13))
                                        .foregroundColor(Color("white-800"))
                                        .multilineTextAlignment(.leading)
                                }

                                Spacer()

                                ZStack {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isSelected ? Color("white-500") : Color.clear)
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(Color("grey-10"), lineWidth: 1)
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(Color("black-500"))
                                            .fontWeight(.semibold)
                                    }
                                }
                                .frame(width: 20, height: 20)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 16)
                            .background(Color("black-450"))
                            .cornerRadius(20)
                        }
                        .contentShape(Rectangle())
                    }
                }
            }
            Spacer()

            Button("Next") {
                if let selected { onGoalSelected(selected) }
            }
            .buttonStyle(CustomButtonStyle(isDisabled: selected == nil))
            .disabled(selected == nil)
        }
    }
}

#Preview {
    GoalsStepView { _ in }
        .padding(.horizontal, 24)
        .background(Color("black-500"))
        .preferredColorScheme(.dark)
}
