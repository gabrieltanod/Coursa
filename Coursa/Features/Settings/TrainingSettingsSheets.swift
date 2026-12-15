//
//  TrainingSettingsSheets.swift
//  Coursa
//
//  Summary
//  -------
//  Settings sheets: run-day reminders and a custom max heart rate.
//

import SwiftUI

// MARK: - Reminders

struct RemindersSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var planSession: PlanSessionStore
    @State private var settings = RunReminders.load()
    @State private var time = Date()
    @State private var permissionDenied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            sheetHeader(title: "Run Reminders", caption: "A nudge on the morning of each run, with what's on the menu.")

            SmallCard {
                Toggle(isOn: $settings.enabled) {
                    Text("Remind me on run days")
                        .font(.custom("Helvetica Neue", size: 17))
                        .foregroundColor(Color("white-500"))
                }
                .tint(Color("green-500"))
            }

            if settings.enabled {
                SmallCard {
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                        .font(.custom("Helvetica Neue", size: 17))
                        .foregroundColor(Color("white-500"))
                }
                if let preview = previewReminder {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("NEXT REMINDER")
                            .font(.custom("Helvetica Neue", size: 11))
                            .kerning(1)
                            .foregroundColor(Color("white-700"))
                        notificationPreview(preview)
                    }
                    .transition(.opacity)
                }
            }

            if permissionDenied {
                Text("Notifications are off for Coursa. Turn them on in iOS Settings to get reminders.")
                    .font(.custom("Helvetica Neue", size: 13))
                    .foregroundColor(Color("orange-500"))
            }

            Spacer()
        }
        .padding(24)
        .background(Color("black-500").ignoresSafeArea())
        .animation(.easeInOut(duration: 0.2), value: settings.enabled)
        .onAppear {
            time = Calendar.current.date(bySettingHour: settings.hour, minute: settings.minute, second: 0, of: Date()) ?? Date()
        }
        .onChange(of: settings.enabled) { enabled in
            guard enabled else { save(); return }
            Task {
                let granted = await RunReminders.requestPermission()
                permissionDenied = !granted
                if !granted { settings.enabled = false }
                save()
            }
        }
        .onChange(of: time) { newTime in
            let c = Calendar.current.dateComponents([.hour, .minute], from: newTime)
            settings.hour = c.hour ?? 7
            settings.minute = c.minute ?? 0
            save()
        }
    }

    private var previewReminder: RunReminders.Reminder? {
        guard let plan = planSession.generatedPlan else { return nil }
        return RunReminders.reminders(for: plan, settings: settings).first
    }

    private func save() {
        RunReminders.save(settings)
        let plan = planSession.generatedPlan
        Task { await RunReminders.reschedule(plan: plan, settings: settings) }
    }

    private func notificationPreview(_ r: RunReminders.Reminder) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "figure.run")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.black)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color("green-500")))
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(r.title).font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text(r.fireDate.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                        .font(.system(size: 12))
                        .foregroundColor(Color("white-700"))
                }
                Text(r.body).font(.system(size: 14))
            }
            .foregroundColor(Color("white-500"))
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 20).fill(.ultraThinMaterial))
    }
}

// MARK: - Max heart rate

struct MaxHeartRateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var planSession: PlanSessionStore
    @State private var useCustom = false
    @State private var value = 190

    private var onboarding: OnboardingData? { OnboardingStore.load() }
    private var estimated: Int { Int(TRIMP.maxHeartRate(fromAge: onboarding?.personalInfo.age ?? 0)) }
    private var current: Int { useCustom ? value : estimated }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            sheetHeader(
                title: "Max Heart Rate",
                caption: "Your zones, alerts and training load are based on it. If you know yours from a test or a race, use it."
            )

            SmallCard {
                Toggle(isOn: $useCustom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use my own value")
                            .font(.custom("Helvetica Neue", size: 17))
                            .foregroundColor(Color("white-500"))
                        Text("Estimated from age: \(estimated) bpm")
                            .font(.custom("Helvetica Neue", size: 13))
                            .foregroundColor(Color("white-700"))
                    }
                }
                .tint(Color("green-500"))
            }

            HStack(alignment: .firstTextBaseline) {
                Text("\(current)")
                    .font(.custom("Helvetica Neue", size: 64))
                    .bold()
                    .foregroundColor(useCustom ? Color("white-500") : Color("white-700"))
                    .contentTransition(.numericText())
                Text("bpm")
                    .font(.custom("Helvetica Neue", size: 20))
                    .foregroundColor(Color("white-700"))
                Spacer()
                if useCustom {
                    Stepper("", value: $value, in: 120...230)
                        .labelsHidden()
                }
            }
            .animation(.snappy, value: current)

            zonePreview

            Spacer()

            Button {
                save()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            } label: {
                Text("Save")
                    .font(.custom("Helvetica Neue", size: 17))
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(Color.white)
                    .cornerRadius(20)
            }
            .buttonStyle(.plain)
        }
        .padding(24)
        .background(Color("black-500").ignoresSafeArea())
        .onAppear {
            if let custom = onboarding?.maxHROverride {
                useCustom = true
                value = custom
            } else {
                value = estimated
            }
        }
    }

    /// Zone 2 range at the chosen max, so the change is tangible.
    private var zonePreview: some View {
        let low = Int(Double(current) * 0.6), high = Int(Double(current) * 0.7)
        return SmallCard {
            HStack {
                Image(systemName: "heart.fill").foregroundColor(Color("green-500"))
                Text("Zone 2 for you: **\(low)–\(high) bpm**")
                    .font(.custom("Helvetica Neue", size: 15))
                    .foregroundColor(Color("white-500"))
            }
        }
    }

    private func save() {
        var o = OnboardingStore.load() ?? OnboardingData()
        o.maxHROverride = useCustom ? value : nil
        OnboardingStore.save(o)
        // The watch's zones use it too.
        SyncService.shared.sendSchedule(for: planSession.generatedPlan)
    }
}

// MARK: - Shared

private func sheetHeader(title: String, caption: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
        Capsule()
            .fill(Color.white.opacity(0.2))
            .frame(width: 36, height: 5)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 8)
        Text(title)
            .font(.custom("Helvetica Neue", size: 28))
            .bold()
            .foregroundColor(Color("white-500"))
        Text(caption)
            .font(.custom("Helvetica Neue", size: 15))
            .foregroundColor(Color("white-700"))
            .fixedSize(horizontal: false, vertical: true)
    }
}
