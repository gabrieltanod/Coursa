//
//  PlanModels.swift
//  Coursa
//
//  Created by Gabriel Tanod on 27/10/25.
//

// ABSTRACT : ini data model buat semua

import Foundation

// MARK: - Plan Enum
enum Plan: String, CaseIterable, Identifiable, Codable, Hashable {
    case baseBuilder = "🏃🏿‍♂️ General Training"
    case endurance = "🧡 Endurance"
    case speed = "💨 Speed"
    case halfMarathonPrep = "🏁 Half Marathon Prep"
    
    var id: String { rawValue }
}

// Replace DayWorkout + old GeneratedPlan with this:
struct GeneratedPlan: Codable, Equatable, Hashable {
    let plan: Plan
    var runs: [ScheduledRun]
    /// Intended minutes per plan week (index 0 = week 1, the week of the
    /// first run). Optional so plans saved before this field still decode;
    /// for those the targets are derived from the runs.
    var weeklyTargetMinutes: [Int]? = nil
    /// Start of the current training block. Runs before it are history from
    /// earlier blocks (kept for statistics); week 1 is this date's week.
    /// nil for the first block (week 1 = week of the first run).
    var blockStartDate: Date? = nil
}

extension Plan {
    /// Name without the leading emoji ("Half Marathon Prep").
    var title: String {
        let parts = rawValue.split(separator: " ", maxSplits: 1)
        return parts.count == 2 ? String(parts[1]) : rawValue
    }

    /// One line on what the block does, for pickers.
    var pitch: String {
        switch self {
        case .baseBuilder: return "Build the habit with easy Zone 2 runs."
        case .endurance: return "Go longer, comfortably, week after week."
        case .speed: return "Add tempo and interval work to get faster."
        case .halfMarathonPrep: return "10 weeks to 21.1 km, finishing with a taper."
        }
    }
}


// MARK: - Core Run Types

enum RunKind: String, Codable, CaseIterable, Identifiable {
    case easy, long, tempo, intervals, recovery, maf
    var id: String { rawValue }
}

enum RunFocus: String, Codable, CaseIterable, Identifiable {
    case endurance, speed, base
    var id: String { rawValue }
}

enum HRZone: Int, Codable, CaseIterable, Identifiable {
    case z1 = 1, z2, z3, z4, z5
    var id: Int { rawValue }
}

// MARK: - Run Templates & Sessions

struct RunTemplate: Codable, Hashable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var kind: RunKind
    var focus: RunFocus
    var targetDurationSec: Int?
    var targetDistanceKm: Double?
    var targetHRZone: HRZone?
    var notes: String?
}

enum RunStatus: String, Codable, Equatable, Hashable {
    case planned, inProgress, completed, skipped
}

struct RunMetrics: Codable, Hashable, Equatable {
    var elapsedSec: Int?
    var distanceKm: Double?
    var avgPaceSecPerKm: Int?
    var avgHR: Int?
    var zoneDuration: [Int: Double] = [:]
}

struct ScheduledRun: Identifiable, Codable, Equatable, Hashable {
    var id: String = UUID().uuidString
    var date: Date
    var template: RunTemplate
    var status: RunStatus = .planned
    var actual: RunMetrics = .init()
    
    var title: String { template.name }
    var subtitle: String {
        var parts: [String] = []
        if let d = template.targetDurationSec { parts.append(Self.mmss(d)) }
        if let km = template.targetDistanceKm { parts.append("\(km.clean) km") }
        if let z = template.targetHRZone { parts.append("HR Zone \(z.rawValue)") }
        return parts.joined(separator: "  •  ")
    }
    
    private static func mmss(_ sec: Int) -> String {
        let m = sec / 60, s = sec % 60
        return String(format: "%d:%02d", m, s)
    }
}


// MARK: - Running Plan Data Model for Send Data to WatchOS

struct RunningPlan: Identifiable, Codable, Hashable{
    var id: String = UUID().uuidString
    var date: Date
    var name: String
    var kind: RunKind?
    var targetDuration: Int?
    var targetDistance: Double?
    var targetHRZone: HRZone?
    var recPace: String?
    var userMaxHR: Double?  // Max heart rate calculated from user's age on iOS
}

extension RunningPlan {
    init(from scheduledRun: ScheduledRun, recPace: String) {
        self.id = scheduledRun.id
        self.date = scheduledRun.date
        self.name = scheduledRun.template.name
        self.kind = scheduledRun.template.kind
        self.targetDuration = scheduledRun.template.targetDurationSec
        self.targetDistance = scheduledRun.template.targetDistanceKm
        self.targetHRZone = scheduledRun.template.targetHRZone
        self.recPace = recPace
    }
}

// MARK: - Running Plan Data Model for Send Data to WatchOS

struct RunningSummary: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var totalTime: Double
    var totalDistance: Double
    var averageHeartRate: Double
    var averagePace: Double
    var zoneDuration: [Int: Double]
    /// When the workout actually started (sent by the watch). Optional so
    /// summaries from older watch builds still decode.
    var startDate: Date? = nil
}

extension RunningSummary {
    init(from scheduledRun: ScheduledRun) {
        self.id = scheduledRun.id
        
        // Use values from scheduledRun.actual (RunMetrics)
        let metrics = scheduledRun.actual
        self.totalTime = Double(metrics.elapsedSec ?? 0)
        self.totalDistance = metrics.distanceKm ?? 0
        self.averageHeartRate = Double(metrics.avgHR ?? 0)
        // RunningSummary.averagePace is minutes per km (watch convention)
        self.averagePace = Double(metrics.avgPaceSecPerKm ?? 0) / 60.0
        self.zoneDuration = metrics.zoneDuration
    }
}


private extension Double {
    var clean: String {
        truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", self) : String(self)
    }
}

// MARK: - Plan & User Ownership

struct TrainingPlan: Codable, Hashable, Identifiable {
    var id: String = UUID().uuidString
    var name: String
    var focus: RunFocus
    var durationWeeks: Int
    var library: [RunTemplate]
}

struct PlanInstance: Codable, Identifiable {
    var id: String = UUID().uuidString
    var plan: TrainingPlan
    var startDate: Date
    var scheduled: [ScheduledRun]
    var canceledAt: Date? = nil

    var completedCount: Int { scheduled.filter { $0.status == .completed }.count }
    var totalCount: Int { scheduled.count }
    var progress: Double { totalCount == 0 ? 0 : Double(completedCount) / Double(totalCount) }
}

extension PlanInstance: Equatable {
    static func == (lhs: PlanInstance, rhs: PlanInstance) -> Bool {
        lhs.id == rhs.id
    }
}

extension PlanInstance: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct UserProfile: Codable, Hashable, Identifiable {
    var id: String = UUID().uuidString
    var name: String
    var activePlan: PlanInstance?
}

extension RunMetrics {
    static var empty: RunMetrics {
        RunMetrics(
            elapsedSec: nil,
            distanceKm: nil,
            avgPaceSecPerKm: nil,
            avgHR: nil,
            zoneDuration: [:]
        )
    }
}

// MARK: - Auto-skip

extension GeneratedPlan {
    /// Returns a copy where every still-`planned` run dated before `now`'s day
    /// is marked `.skipped`. Completed, skipped and in-progress runs, and runs
    /// today or later, are untouched. `changed` is false when nothing moved.
    func autoSkippingPastRuns(
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (plan: GeneratedPlan, changed: Bool) {
        let today = calendar.startOfDay(for: now)
        var copy = self
        var changed = false
        for i in copy.runs.indices
        where copy.runs[i].status == .planned
            && calendar.startOfDay(for: copy.runs[i].date) < today {
            copy.runs[i].status = .skipped
            changed = true
        }
        return (copy, changed)
    }
}

// MARK: - Planned distance estimates

extension RunKind {
    /// Easy-effort sessions (Zone 1–2) whose distance can be estimated from
    /// the runner's Zone 2 pace. Tempo/interval pace depends on the zone, so
    /// those keep no distance target.
    var isEasyEffort: Bool {
        switch self {
        case .easy, .long, .maf, .recovery: return true
        case .tempo, .intervals: return false
        }
    }
}

extension RunTemplate {
    /// Planned duration ÷ pace, rounded to 0.1 km. Nil when either is missing.
    static func estimatedDistanceKm(durationSec: Int?, paceSecPerKm: Double) -> Double? {
        guard let durationSec, durationSec > 0, paceSecPerKm > 0 else { return nil }
        return (Double(durationSec) / paceSecPerKm * 10).rounded() / 10
    }
}

extension GeneratedPlan {
    /// Re-estimates the target distance of every still-planned easy-effort run
    /// from its duration at `paceSecPerKm`, so run cards follow the plan and
    /// the runner's current pace. Completed/skipped runs and tempo/interval
    /// sessions are left alone.
    func refreshingEstimatedDistances(paceSecPerKm: Double) -> (plan: GeneratedPlan, changed: Bool) {
        var copy = self
        var changed = false
        for i in copy.runs.indices
        where copy.runs[i].status == .planned && copy.runs[i].template.kind.isEasyEffort {
            let estimate = RunTemplate.estimatedDistanceKm(
                durationSec: copy.runs[i].template.targetDurationSec,
                paceSecPerKm: paceSecPerKm
            )
            if copy.runs[i].template.targetDistanceKm != estimate {
                copy.runs[i].template.targetDistanceKm = estimate
                changed = true
            }
        }
        return (copy, changed)
    }
}

// MARK: - Upcoming runs on the watch

/// The phone sends the next planned runs to the watch so it can show today's
/// run (and start it) without the phone nearby. Shared by both apps.
enum WatchSchedule {
    static let type = "schedule"

    static func encode(_ runs: [RunningPlan], sentAt: Date = Date()) -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(runs) else { return nil }
        return ["type": type, "runs": data, "sentAt": sentAt.timeIntervalSince1970]
    }

    static func decode(_ dictionary: [String: Any]) -> (runs: [RunningPlan], sentAt: Date)? {
        guard dictionary["type"] as? String == type,
              let data = dictionary["runs"] as? Data,
              let runs = try? JSONDecoder().decode([RunningPlan].self, from: data)
        else { return nil }
        let sentAt = (dictionary["sentAt"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? .distantPast
        return (runs, sentAt)
    }

    /// The run to show as today's: the one the phone sent directly (it was
    /// opened/started there) when it's for today or later and nothing is
    /// scheduled today; otherwise the first not-yet-done run dated today.
    static func todayPlan(
        direct: RunningPlan?, schedule: [RunningPlan], completed: Set<String>,
        now: Date = Date(), calendar: Calendar = .current
    ) -> RunningPlan? {
        let today = calendar.startOfDay(for: now)
        let scheduledToday = schedule
            .filter { calendar.isDate($0.date, inSameDayAs: now) && !completed.contains($0.id) }
            .sorted { $0.date < $1.date }
            .first
        if let direct, !completed.contains(direct.id), direct.date >= today,
           calendar.isDate(direct.date, inSameDayAs: now) || scheduledToday == nil {
            return direct
        }
        return scheduledToday
    }

    /// The next few runs after today.
    static func upcoming(
        schedule: [RunningPlan], completed: Set<String>, excluding todayID: String?,
        now: Date = Date(), limit: Int = 3, calendar: Calendar = .current
    ) -> [RunningPlan] {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        return Array(schedule
            .filter { $0.date >= tomorrow && !completed.contains($0.id) && $0.id != todayID }
            .sorted { $0.date < $1.date }
            .prefix(limit))
    }
}
