//
//  RunReminders.swift
//  Coursa
//
//  Summary
//  -------
//  Local notifications on run days ("Tempo Run today · 25 min in Zone 3").
//  Rescheduled whenever the plan or the reminder settings change; only the
//  next two weeks are scheduled (iOS keeps at most 64 pending requests).
//

import Foundation
import UserNotifications

enum RunReminders {
    static let idPrefix = "coursa.run."
    private static let enabledKey = "coursa.reminders.enabled"
    private static let hourKey = "coursa.reminders.hour"
    private static let minuteKey = "coursa.reminders.minute"
    static let horizonDays = 14

    struct Settings: Equatable {
        var enabled: Bool = false
        var hour: Int = 7
        var minute: Int = 0

        var timeText: String { String(format: "%d:%02d", hour, minute) }
    }

    static func load(defaults: UserDefaults = .standard) -> Settings {
        Settings(
            enabled: defaults.bool(forKey: enabledKey),
            hour: defaults.object(forKey: hourKey) as? Int ?? 7,
            minute: defaults.object(forKey: minuteKey) as? Int ?? 0
        )
    }

    static func save(_ s: Settings, defaults: UserDefaults = .standard) {
        defaults.set(s.enabled, forKey: enabledKey)
        defaults.set(s.hour, forKey: hourKey)
        defaults.set(s.minute, forKey: minuteKey)
    }

    struct Reminder: Equatable {
        var id: String
        var fireDate: Date
        var title: String
        var body: String
    }

    /// What to schedule: one reminder per planned run in the next two weeks,
    /// on the run's day at the chosen time, skipping times already passed.
    static func reminders(for plan: GeneratedPlan, settings: Settings, now: Date = Date()) -> [Reminder] {
        guard settings.enabled else { return [] }
        let cal = Calendar.current
        let horizon = cal.date(byAdding: .day, value: horizonDays, to: cal.startOfDay(for: now))!
        return plan.runs
            .filter { $0.status == .planned && $0.date < horizon }
            .compactMap { run -> Reminder? in
                guard let fire = cal.date(bySettingHour: settings.hour, minute: settings.minute, second: 0, of: run.date),
                      fire > now else { return nil }
                return Reminder(id: idPrefix + run.id, fireDate: fire, title: title(for: run), body: body(for: run))
            }
            .sorted { $0.fireDate < $1.fireDate }
    }

    static func title(for run: ScheduledRun) -> String {
        "\(run.template.name) today"
    }

    static func body(for run: ScheduledRun) -> String {
        let minutes = (run.template.targetDurationSec ?? 0) / 60
        let zone = run.template.targetHRZone?.rawValue ?? 2
        let cue: String
        switch run.template.kind {
        case .tempo: cue = "Comfortably hard, steady breathing."
        case .intervals: cue = "Hard bursts, easy recoveries."
        case .long: cue = "Slow and long. Bring water."
        case .maf: cue = "Let your heart set the pace."
        case .recovery: cue = "Barely-there effort."
        case .easy: cue = "Keep it conversational."
        }
        return "\(minutes) min in Zone \(zone). \(cue)"
    }

    // MARK: - System

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func reschedule(plan: GeneratedPlan?, settings: Settings = load()) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(
            withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(idPrefix) }
        )
        guard let plan, settings.enabled else { return }
        for r in reminders(for: plan, settings: settings) {
            let content = UNMutableNotificationContent()
            content.title = r.title
            content.body = r.body
            content.sound = .default
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: r.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: r.id, content: content, trigger: trigger))
        }
    }
}
