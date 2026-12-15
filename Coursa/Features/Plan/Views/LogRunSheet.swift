//
//  LogRunSheet.swift
//  Coursa
//
//  Summary
//  -------
//  Log a run by hand: ran without the watch, or the watch data never made
//  it. Goes through the same path as a watch summary, so it counts for the
//  weekly review. "How did it feel" stands in for heart rate when there's
//  no reading.
//

import SwiftUI

struct LogRunSheet: View {
    let run: ScheduledRun
    var onLogged: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var planSession: PlanSessionStore

    @State private var minutes: Int
    @State private var distanceText: String
    @State private var heartRateText = ""
    @State private var effort: ManualEffort = .easy
    @FocusState private var focusedField: Field?

    private enum Field { case distance, heartRate }

    init(run: ScheduledRun, onLogged: @escaping () -> Void = {}) {
        self.run = run
        self.onLogged = onLogged
        _minutes = State(initialValue: max(1, (run.template.targetDurationSec ?? 1800) / 60))
        _distanceText = State(initialValue: run.template.targetDistanceKm.map { String(format: "%.1f", $0) } ?? "")
        _effort = State(initialValue: run.template.kind.isEasyEffort ? .easy : .hard)
    }

    private var distanceKm: Double {
        Double(distanceText.replacingOccurrences(of: ",", with: ".")) ?? 0
    }

    private var heartRate: Int? {
        Int(heartRateText).flatMap { (60...230).contains($0) ? $0 : nil }
    }

    private var paceText: String? {
        guard distanceKm > 0 else { return nil }
        return PaceRecommendationHelper.formatPace(secondsPerKm: Double(minutes * 60) / distanceKm)
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(run.title)
                            .font(.custom("Helvetica Neue", size: 28))
                            .bold()
                            .foregroundColor(Color("white-500"))
                        Text(run.date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                            .font(.custom("Helvetica Neue", size: 15))
                            .foregroundColor(Color("white-700"))
                    }

                    durationCard

                    HStack(spacing: 8) {
                        inputCard(title: "Distance", unit: "km", text: $distanceText, field: .distance, keyboard: .decimalPad, placeholder: "0.0")
                        inputCard(title: "Avg heart rate", unit: "bpm", text: $heartRateText, field: .heartRate, keyboard: .numberPad, placeholder: "optional")
                    }

                    if let paceText {
                        HStack(spacing: 8) {
                            Image(systemName: "speedometer")
                            Text("Pace \(paceText)")
                        }
                        .font(.custom("Helvetica Neue", size: 15))
                        .foregroundColor(Color("green-500"))
                    }

                    if heartRate == nil {
                        effortPicker
                    }
                }
                .padding(24)
                .padding(.bottom, 100)
            }
            .background(Color("black-500").ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                Button {
                    planSession.logManualRun(
                        id: run.id, durationSec: minutes * 60, distanceKm: distanceKm,
                        avgHR: heartRate, effort: effort
                    )
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    dismiss()
                    onLogged()
                } label: {
                    Text("Save run")
                        .font(.custom("Helvetica Neue", size: 17))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(Color.white)
                        .cornerRadius(20)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
                .background(Color("black-500"))
            }
            .navigationTitle("Log run")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(Color("white-500"))
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Pieces

    private var durationCard: some View {
        SmallCard {
            Text("Duration")
                .font(.custom("Helvetica Neue", size: 13))
                .foregroundColor(Color("white-700"))
            HStack(alignment: .firstTextBaseline) {
                Text("\(minutes)")
                    .font(.custom("Helvetica Neue", size: 48))
                    .bold()
                    .foregroundColor(Color("white-500"))
                    .contentTransition(.numericText())
                Text("min")
                    .font(.custom("Helvetica Neue", size: 17))
                    .foregroundColor(Color("white-700"))
                Spacer()
                stepButton("minus") { minutes = max(1, minutes - 5) }
                stepButton("plus") { minutes = min(600, minutes + 5) }
            }
            if let target = run.template.targetDurationSec {
                Text("Planned \(target / 60) min")
                    .font(.custom("Helvetica Neue", size: 13))
                    .foregroundColor(Color("white-700"))
            }
        }
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.snappy) { action() }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(Color("white-500"))
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    private func inputCard(
        title: String, unit: String, text: Binding<String>, field: Field,
        keyboard: UIKeyboardType, placeholder: String
    ) -> some View {
        SmallCard {
            Text(title)
                .font(.custom("Helvetica Neue", size: 13))
                .foregroundColor(Color("white-700"))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                TextField(placeholder, text: text)
                    .keyboardType(keyboard)
                    .focused($focusedField, equals: field)
                    .font(.custom("Helvetica Neue", size: 24))
                    .foregroundColor(Color("white-500"))
                Text(unit)
                    .font(.custom("Helvetica Neue", size: 15))
                    .foregroundColor(Color("white-700"))
            }
        }
        .onTapGesture { focusedField = field }
    }

    private var effortPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How did it feel?")
                .font(.custom("Helvetica Neue", size: 20))
                .foregroundColor(Color("white-500"))
            Text("No heart rate? Your effort helps us weigh this run.")
                .font(.custom("Helvetica Neue", size: 13))
                .foregroundColor(Color("white-700"))
            HStack(spacing: 8) {
                ForEach(ManualEffort.allCases) { option in
                    let selected = option == effort
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        effort = option
                    } label: {
                        VStack(spacing: 4) {
                            Text(option.title)
                                .font(.custom("Helvetica Neue", size: 15))
                                .fontWeight(.medium)
                            Text(option.caption)
                                .font(.custom("Helvetica Neue", size: 11))
                                .opacity(0.8)
                        }
                        .foregroundColor(selected ? .black : Color("white-500"))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 16)
                                .fill(selected ? Color("white-500") : Color("black-450"))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
