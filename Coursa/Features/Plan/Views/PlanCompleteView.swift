//
//  PlanCompleteView.swift
//  Coursa
//
//  Summary
//  -------
//  Shown when a training block is finished: an animated recap of the block
//  and a picker for the next one (keep the goal or switch), starting from
//  the level the runner actually reached.
//

import SwiftUI

struct PlanCompleteView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var planSession: PlanSessionStore

    @State private var ringProgress: CGFloat = 0
    @State private var showStats = false
    @State private var nextGoal: Plan = .baseBuilder
    @State private var startChoice: StartChoice = .nextMonday

    enum StartChoice: String, CaseIterable, Identifiable {
        case today = "Today"
        case nextMonday = "Next Monday"
        var id: String { rawValue }
    }

    private var recap: PlanRecap? {
        planSession.generatedPlan.map(PlanRecap.make(from:))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color("black-500").ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    hero
                    if let recap {
                        statsGrid(recap)
                            .opacity(showStats ? 1 : 0)
                            .offset(y: showStats ? 0 : 16)
                        nextBlockSection(current: recap.plan)
                    }
                }
                .padding(.bottom, 140)
            }

            actions
        }
        .ignoresSafeArea(edges: .top)
        .onAppear {
            if let plan = recap?.plan { nextGoal = Self.suggestion(after: plan) }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            withAnimation(.easeOut(duration: 1.2).delay(0.2)) {
                ringProgress = CGFloat(recap?.completionRate ?? 0)
            }
            withAnimation(.easeOut(duration: 0.5).delay(0.6)) { showStats = true }
        }
    }

    // MARK: - Hero

    private var hero: some View {
        ZStack(alignment: .bottom) {
            Image("CoursaImages/AdjustPlanSheet")
                .resizable()
                .scaledToFill()
                .frame(height: 300)
                .clipped()
                .overlay(
                    LinearGradient(colors: [.clear, Color("black-500")], startPoint: .top, endPoint: .bottom)
                )

            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .stroke(Color("white-500").opacity(0.2), lineWidth: 9)
                    Circle()
                        .trim(from: 0, to: ringProgress)
                        .stroke(Color("green-500"), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text("\(recap?.completedRuns ?? 0)")
                            .font(.custom("Helvetica Neue", size: 34))
                            .bold()
                            .foregroundColor(Color("white-500"))
                        Text("of \(recap?.totalRuns ?? 0) runs")
                            .font(.custom("Helvetica Neue", size: 13))
                            .foregroundColor(Color("white-700"))
                    }
                }
                .frame(width: 118, height: 118)

                Text("Plan complete")
                    .font(.custom("Helvetica Neue", size: 15))
                    .foregroundColor(Color("white-700"))
                    .textCase(.uppercase)
                    .kerning(1.2)

                Text(recap?.headline ?? "")
                    .font(.custom("Helvetica Neue", size: 34, relativeTo: .largeTitle))
                    .fontWeight(.bold)
                    .foregroundColor(Color("green-500"))
                    .multilineTextAlignment(.center)

                if let recap {
                    Text("\(recap.weeks) weeks of \(recap.plan.title)")
                        .font(.custom("Helvetica Neue", size: 17))
                        .foregroundColor(Color("white-500"))
                }
            }
            .padding(.horizontal, 24)
        }
    }

    // MARK: - Stats

    private func statsGrid(_ r: PlanRecap) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                stat("Distance", String(format: "%.1f km", r.totalKm), icon: "point.topleft.down.to.point.bottomright.curvepath")
                stat("Time on feet", Self.hoursText(r.totalMinutes), icon: "clock")
                stat("Longest run", r.longestRunKm > 0 ? String(format: "%.1f km", r.longestRunKm) : "\(r.longestRunMinutes) min", icon: "road.lanes")
                stat("Best streak", "\(r.bestStreak) runs", icon: "flame")
                stat("Easy effort", r.easyShare.map { "\(Int(($0 * 100).rounded()))%" } ?? "–", icon: "heart")
                stat("Consistency", "\(Int((r.consistency * Double(r.weeks)).rounded()))/\(r.weeks) wks", icon: "calendar")
            }

            if let growth = r.growth {
                SmallCard {
                    HStack(spacing: 12) {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(Color("green-500"))
                        Text("Your biggest week was **\(Int((growth * 100).rounded()))% more** running than your first.")
                            .font(.custom("Helvetica Neue", size: 15))
                            .foregroundColor(Color("white-500"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.horizontal, 24)
    }

    private func stat(_ title: String, _ value: String, icon: String) -> some View {
        SmallCard {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.custom("Helvetica Neue", size: 13))
            }
            .foregroundColor(Color("white-700"))
            Spacer(minLength: 8)
            Text(value)
                .font(.custom("Helvetica Neue", size: 24))
                .bold()
                .foregroundColor(Color("white-500"))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    // MARK: - Next block

    private func nextBlockSection(current: Plan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What's next?")
                .font(.custom("Helvetica Neue", size: 22))
                .fontWeight(.medium)
                .foregroundColor(Color("white-500"))
            Text("Your next block starts from the level you reached, not from scratch.")
                .font(.custom("Helvetica Neue", size: 15))
                .foregroundColor(Color("white-700"))
                .padding(.bottom, 4)

            ForEach(Plan.allCases) { goal in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.easeInOut(duration: 0.2)) { nextGoal = goal }
                } label: {
                    goalRow(goal, current: current)
                }
                .buttonStyle(.plain)
            }

            Picker("Start", selection: $startChoice) {
                ForEach(StartChoice.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.top, 8)
        }
        .padding(.horizontal, 24)
    }

    private func goalRow(_ goal: Plan, current: Plan) -> some View {
        let selected = goal == nextGoal
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(goal.title)
                        .font(.custom("Helvetica Neue", size: 17))
                        .fontWeight(.medium)
                        .foregroundColor(Color("white-500"))
                    if goal == current {
                        tag("Continue", color: Color("white-500").opacity(0.15))
                    } else if goal == Self.suggestion(after: current) {
                        tag("Suggested", color: Color("green-500").opacity(0.25))
                    }
                }
                Text(goal.pitch)
                    .font(.custom("Helvetica Neue", size: 13))
                    .foregroundColor(Color("white-700"))
            }
            Spacer()
            ZStack {
                Circle().stroke(selected ? Color("green-500") : Color("grey-10"), lineWidth: 1.5)
                if selected {
                    Circle().fill(Color("green-500")).padding(5)
                }
            }
            .frame(width: 22, height: 22)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .background(Color("black-450"))
        .cornerRadius(20)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(selected ? Color("green-500").opacity(0.6) : .clear, lineWidth: 1)
        )
    }

    private func tag(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.custom("Helvetica Neue", size: 11))
            .fontWeight(.medium)
            .foregroundColor(Color("white-500"))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color))
    }

    // MARK: - Actions

    private var actions: some View {
        VStack(spacing: 10) {
            Button {
                let started = planSession.startNextBlock(goal: nextGoal, startDate: startDate)
                UINotificationFeedbackGenerator().notificationOccurred(started ? .success : .error)
                if started { dismiss() }
            } label: {
                Text("Start \(nextGoal.title)")
                    .font(.custom("Helvetica Neue", size: 17))
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(Color.white)
                    .cornerRadius(20)
            }
            .buttonStyle(.plain)

            Button("Not now") { dismiss() }
                .font(.custom("Helvetica Neue", size: 15))
                .foregroundColor(Color("white-700"))
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 32)
        .background(
            LinearGradient(colors: [Color("black-500").opacity(0), Color("black-500")], startPoint: .top, endPoint: .center)
                .ignoresSafeArea()
        )
    }

    private var startDate: Date {
        let today = Calendar.current.startOfDay(for: Date())
        switch startChoice {
        case .today: return today
        case .nextMonday:
            var cal = Calendar(identifier: .gregorian)
            cal.firstWeekday = 2
            return cal.nextDate(after: today, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime) ?? today
        }
    }

    // MARK: - Helpers

    /// A natural next step after each goal.
    static func suggestion(after plan: Plan) -> Plan {
        switch plan {
        case .baseBuilder: return .endurance
        case .endurance: return .halfMarathonPrep
        case .speed: return .halfMarathonPrep
        case .halfMarathonPrep: return .baseBuilder
        }
    }

    static func hoursText(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes) min"
    }
}

#Preview {
    PlanCompleteView()
        .environmentObject(PlanSessionStore())
        .preferredColorScheme(.dark)
}
