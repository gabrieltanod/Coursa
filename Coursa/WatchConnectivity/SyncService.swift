//
//  SyncService.swift
//  Coursa
//
//  Created by Chairal Octavyanz on 10/11/25.
//

import Combine
import Foundation
import WatchConnectivity

/**
 * A comprehensive synchronization service that manages communication between iOS and watchOS
 * platforms using WatchConnectivity framework for a running/fitness application.
 *
 * `SyncService` acts as a bidirectional bridge, handling:
 * - Sending running plans and workout commands from iOS to watchOS
 * - Receiving workout summaries from watchOS to iOS
 * - Managing WatchConnectivity session lifecycle and reliability
 * - Providing retry mechanisms for simulator environments
 *
 * ## Architecture
 *
 * The service follows a singleton pattern with platform-specific initialization:
 * - **iOS**: Manages workout plans, sends commands to watch, receives summaries
 * - **watchOS**: Receives plans/commands, sends workout summaries back to iOS
 *
 * ## Key Responsibilities
 *
 * ### iOS Platform
 * - Send `RunningPlan` objects to paired Apple Watch
 * - Send start/stop workout commands to trigger watch-based workouts
 * - Receive and process `RunningSummary` data from completed watch workouts
 * - Apply received summaries to `PlanSessionStore` for persistence
 *
 * ### watchOS Platform
 * - Receive workout plans and commands from iOS companion app
 * - Forward workout commands to `WorkoutManager` for execution
 * - Send completed workout summaries back to iOS
 * - Handle activation retry logic for simulator reliability
 *
 * ## Message Types
 *
 * ### Data Transfer Objects
 * - **RunningPlan**: Contains workout plan details (duration, distance, HR zone, pace)
 * - **RunningSummary**: Contains completed workout metrics and heart rate zone data
 * - **Commands**: Start/stop workout instructions with plan identifiers
 *
 * ### Communication Methods
 * - `sendMessage(_:replyHandler:errorHandler:)`: Real-time messaging when watch is reachable
 * - `updateApplicationContext(_:)`: Background transfer for offline/background scenarios
 * - Automatic fallback between methods based on connectivity
 *
 * ## Reliability Features
 *
 * ### Pending Data Queue
 * - iOS: Queues unsent plans and commands during session inactivity
 * - watchOS: Queues summaries until session becomes available
 * - Automatic retry when session activation completes
 *
 * ### Simulator Support
 * - Enhanced logging for troubleshooting connectivity issues
 * - Retry mechanisms for session activation (watchOS only)
 * - Comprehensive error reporting and recovery suggestions
 *
 * ## Session Management
 *
 * ### Activation States
 * - Monitors `WCSessionActivationState` changes
 * - Handles session reactivation on iOS (required by WatchConnectivity)
 * - Provides activation retry logic for unreliable simulator environments
 *
 * ### Delegate Methods
 * - `activationDidCompleteWith`: Handles session activation completion
 * - `didReceiveMessage`: Processes incoming real-time messages
 * - `didReceiveApplicationContext`: Handles background data transfers
 * - Platform-specific session lifecycle management
 *
 * ## Usage Examples
 *
 * ### iOS: Send Plan to Watch
 * ```swift
 * let plan = RunningPlan(name: "5K Run", targetDistance: 5.0, ...)
 * SyncService.shared.sendPlanToWatchOS(plan: plan)
 * ```
 *
 * ### iOS: Start Workout on Watch
 * ```swift
 * SyncService.shared.sendStartCommandToWatchOS(plan: plan)
 * ```
 *
 * ### watchOS: Send Summary to iOS
 * ```swift
 * let summary = RunningSummary(totalTime: 1800, totalDistance: 5.0, ...)
 * SyncService.shared.sendSummaryToiOS(summary: summary)
 * ```
 *
 * ## Error Handling
 *
 * ### Common Scenarios
 * - Session not activated: Data queued for later transmission
 * - Watch not reachable: Automatic fallback to background context
 * - Send failures: Retry mechanisms with exponential backoff
 * - Simulator limitations: Enhanced debugging and manual retry options
 *
 * ### Logging
 * - Comprehensive console logging for debugging
 * - Platform-specific log prefixes (iOS:/watchOS:)
 * - Detailed error messages with troubleshooting guidance
 *
 * ## Thread Safety
 *
 * - Main queue dispatch for UI-related property updates
 * - Background queue tolerance for WatchConnectivity operations
 * - Published properties for SwiftUI integration
 *
 * ## Dependencies
 *
 * ### iOS
 * - `PlanSessionStore`: For applying received workout summaries
 * - `RunningPlan`, `RunningSummary`: Data models for workout information
 *
 * ### watchOS
 * - `WorkoutManager`: For executing received workout commands
 * - Timer-based retry mechanisms for session reliability
 *
 * ## Simulator Considerations
 *
 * WatchConnectivity has known limitations in Simulator environments:
 * - Session activation may fail silently or take extended time
 * - Companion app installation detection is unreliable
 * - Message delivery is not guaranteed
 *
 * The service includes extensive simulator-specific logging and retry logic
 * to improve development experience, but physical device testing is recommended
 * for production validation.
 */
class SyncService: NSObject, WCSessionDelegate, ObservableObject {
    
    static let shared = SyncService()
    
    @Published var summary: RunningSummary?
    @Published var plan: RunningPlan?
    @Published var isSessionActivated: Bool = false
    
    private var session: WCSession = .default
    
#if os(iOS)
    private var pendingRunningPlan: RunningPlan?
    private weak var planSession: PlanSessionStore?
    private var pendingStartCommand: String?
    private var pendingOpenPlanDetailsCommand: RunningPlan?
#endif
    
#if os(iOS)
    private var scheduleCancellable: AnyCancellable?
    private var pendingSchedule: [String: Any]?
    private var lastSentSchedule: [RunningPlan]?
#endif

#if os(watchOS)
    /// Next planned runs from the phone (kept across launches).
    @Published var schedule: [RunningPlan] = []
    /// Runs finished on this watch, so they stop showing as today's run.
    @Published var completedRunIDs: Set<String> = []
    static let scheduleKey = "coursa.watch.schedule"
    static let lastPlanKey = "coursa.watch.lastPlan"
    static let completedKey = "coursa.watch.completedRunIDs"
    private var scheduleSentAt: Date = .distantPast
#endif

#if os(watchOS)
    @Published var isActivationInProgress: Bool = false
    private var activationRetryTimer: Timer?
    private var activationRetryCount: Int = 0
    private let maxActivationRetries: Int = 3
    private let activationRetryDelay: TimeInterval = 5.0
#endif
    
#if os(iOS)
    init(
        session: WCSession = .default,
        planSession: PlanSessionStore? = nil
    ) {
        super.init()
        self.session = session
        self.planSession = planSession
        self.session.delegate = self
        print("iOS: SyncService initialized")
        self.connect()
    }
#else
    init(session: WCSession = .default) {
        super.init()
        self.session = session
        self.session.delegate = self
        restorePersistedPlans()
        print("watchOS: SyncService initialized")
        self.connect()
    }
#endif
    
#if os(iOS)
    func attach(planSession: PlanSessionStore) {
        print(
            "iOS: attaching PlanSessionStore (\(Unmanaged.passUnretained(planSession).toOpaque())) to SyncService (\(Unmanaged.passUnretained(self).toOpaque()))"
        )
        self.planSession = planSession
        // Keep the watch's list of upcoming runs current whenever the plan
        // changes (generation, adjustment, run completed, schedule change).
        scheduleCancellable = planSession.$generatedPlan
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] plan in self?.sendSchedule(for: plan) }
    }

    /// The next planned runs, as the watch needs them.
    static func scheduleRuns(
        from plan: GeneratedPlan, onboarding: OnboardingData?, now: Date = Date(), limit: Int = 10
    ) -> [RunningPlan] {
        let today = Calendar.current.startOfDay(for: now)
        let recPace = PaceRecommendationHelper.calculateRecommendedPace(plan: plan, onboarding: onboarding)
        let maxHR = onboarding.map { TRIMP.maxHeartRate(fromAge: $0.personalInfo.age) }
        return plan.runs
            .filter { $0.status == .planned && $0.date >= today }
            .sorted { $0.date < $1.date }
            .prefix(limit)
            .map { run in
                var r = RunningPlan(from: run, recPace: recPace)
                r.userMaxHR = maxHR
                return r
            }
    }

    func sendSchedule(for plan: GeneratedPlan?) {
        guard let plan else { return }
        let runs = Self.scheduleRuns(from: plan, onboarding: OnboardingStore.load())
        guard runs != lastSentSchedule, let payload = WatchSchedule.encode(runs) else { return }
        guard session.activationState == .activated else {
            pendingSchedule = payload
            return
        }
        guard session.isPaired, session.isWatchAppInstalled else { return }
        // Only the newest list matters: drop older ones still queued.
        for transfer in session.outstandingUserInfoTransfers
        where transfer.userInfo["type"] as? String == WatchSchedule.type {
            transfer.cancel()
        }
        session.transferUserInfo(payload)
        lastSentSchedule = runs
        pendingSchedule = nil
        print("iOS: 📅 Sent \(runs.count) upcoming runs to the watch")
    }

    private func sendPendingScheduleIfNeeded() {
        guard let payload = pendingSchedule, session.isPaired, session.isWatchAppInstalled else { return }
        session.transferUserInfo(payload)
        pendingSchedule = nil
    }
#endif
    
    func connect() {
        guard WCSession.isSupported() else {
            print("WCSession is not supported on this device")
            return
        }
        
#if os(watchOS)
        // Check if iOS companion app is installed (warning only in simulators)
        // NOTE: In simulators, isCompanionAppInstalled may return false even when iOS app is running
        // We'll still attempt activation regardless, as simulators have limitations
        if !session.isCompanionAppInstalled {
            print(
                "watchOS: ⚠️ WARNING - iOS companion app appears not installed: \(session.isCompanionAppInstalled)"
            )
            print("watchOS: NOTE: In simulators, this check is unreliable. Attempting activation anyway...")
            print("watchOS: Make sure:")
            print("  1. iOS app is running in iOS Simulator FIRST")
            print("  2. Watch app is launched from 'Watch Coursa via iOS Coursa' scheme")
            print("  3. Both simulators are running the same app")
            print("watchOS: Proceeding with activation attempt despite warning...")
        } else {
            print("watchOS: ✅ iOS companion app is installed: \(session.isCompanionAppInstalled)")
        }
        print("watchOS: Activation state before activate(): \(session.activationState.rawValue)")
#endif
        
#if os(iOS)
        // Check if watch app is installed (warning only, still try to activate)
        if !session.isWatchAppInstalled {
            print("iOS: WARNING - Watch app is not installed on paired watch")
        }
        
        print("iOS: Watch app installed: \(session.isWatchAppInstalled), Paired: \(session.isPaired)")
#endif
        
        if session.activationState == .activated {
            print("WCSession already activated")
            DispatchQueue.main.async {
                self.isSessionActivated = true
            }
#if os(watchOS)
            // Send any pending summary
            sendPendingSummaryIfNeeded()
#endif
        } else {
            let stateDescription: String
            switch session.activationState {
            case .notActivated:
                stateDescription = "notActivated"
            case .inactive:
                stateDescription = "inactive"
            case .activated:
                stateDescription = "activated"
            @unknown default:
                stateDescription =
                "unknown(\(session.activationState.rawValue))"
            }
            
            print(
                "Activating WCSession... (Current state: \(stateDescription))"
            )
#if os(watchOS)
            isActivationInProgress = true
            activationRetryCount = 0
#endif
            session.activate()
            
#if os(watchOS)
            // Set up a timer to check activation status and retry if needed (for simulator scenarios)
            scheduleActivationCheck()
#endif
        }
    }
    
#if os(watchOS)
    /// Schedule a check to see if activation completed, and retry if needed
    private func scheduleActivationCheck() {
        // Cancel any existing timer
        activationRetryTimer?.invalidate()
        
        // Check activation status after a delay
        // Use RunLoop.main to ensure timer runs on main thread
        activationRetryTimer = Timer.scheduledTimer(
            withTimeInterval: activationRetryDelay,
            repeats: false
        ) { [weak self] _ in
            guard let self = self else { return }
            
            // Check activation state directly (may have changed even if delegate didn't fire)
            let currentState = self.session.activationState
            
            print(
                "watchOS: Activation check #\(self.activationRetryCount + 1) - Current state: \(currentState.rawValue)"
            )
            
            // If activated, update state and send pending data
            if currentState == .activated {
                print("watchOS: ✅ Activation detected (state check)!")
                DispatchQueue.main.async {
                    self.isSessionActivated = true
                    self.isActivationInProgress = false
                    self.activationRetryCount = 0
                    self.activationRetryTimer?.invalidate()
                    self.sendPendingSummaryIfNeeded()
                }
                return
            }
            
            // If still not activated and haven't exceeded retry limit
            if self.activationRetryCount < self.maxActivationRetries
                && !self.isSessionActivated
            {
                self.activationRetryCount += 1
                print(
                    "watchOS: Retry attempt #\(self.activationRetryCount)/\(self.maxActivationRetries)"
                )
                print("watchOS: Calling session.activate() again...")
                
                // Retry activation
                DispatchQueue.main.async {
                    self.isActivationInProgress = true
                    self.session.activate()
                }
                
                // Schedule next check
                self.scheduleActivationCheck()
            } else if self.activationRetryCount >= self.maxActivationRetries
            {
                print(
                    "watchOS: ❌ Max activation retries (\(self.maxActivationRetries)) reached"
                )
                print("watchOS: Current state: \(currentState.rawValue)")
                print(
                    "watchOS: ⚠️ SIMULATOR LIMITATION: This is expected behavior in simulators."
                )
                print(
                    "watchOS: The session may activate later, or you may need to test on physical devices."
                )
                DispatchQueue.main.async {
                    self.isActivationInProgress = false
                    self.activationRetryTimer?.invalidate()
                }
            }
        }
        
        // Add timer to main run loop
        if let timer = activationRetryTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }
    
    /// Manual retry method that can be called from UI if needed
    func retryActivation() {
        guard session.activationState != .activated else {
            print("watchOS: Session is already activated")
            return
        }
        
        print("watchOS: Manual activation retry requested")
        activationRetryCount = 0
        isActivationInProgress = true
        session.activate()
        scheduleActivationCheck()
    }
#endif
    
    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        // Note: This delegate may not be called reliably in simulators
#if os(watchOS)
        print(
            "watchOS: activationDidCompleteWith delegate called - State: \(activationState.rawValue), Error: \(String(describing: error))"
        )
#endif
        
        DispatchQueue.main.async {
#if os(watchOS)
            // Don't set isActivationInProgress = false here if not activated
            // Let the retry mechanism handle it
            if activationState == .activated {
                self.isActivationInProgress = false
            }
#endif
            
            let stateDescription: String
            switch activationState {
            case .notActivated:
                stateDescription = "notActivated"
            case .inactive:
                stateDescription = "inactive"
            case .activated:
                stateDescription = "activated"
            @unknown default:
                stateDescription = "unknown(\(activationState.rawValue))"
            }
            
            if activationState == .activated {
                self.isSessionActivated = true
#if os(iOS)
                print("iOS: ✅ WCSession activated successfully")
                print("iOS: Session reachable: \(session.isReachable)")
                print(
                    "iOS: Watch app installed: \(session.isWatchAppInstalled)"
                )
                print(
                    "iOS: Activation state: \(session.activationState.rawValue)"
                )
                
                self.sendPendingRunningPlanIfNeeded()
                self.sendPendingStartCommandIfNeeded()
                self.sendPendingScheduleIfNeeded()
#endif
#if os(watchOS)
                print("watchOS: ✅ WCSession activated successfully")
                print("watchOS: Session reachable: \(session.isReachable)")
                print(
                    "watchOS: Companion app installed: \(session.isCompanionAppInstalled)"
                )
                print(
                    "watchOS: Activation state: \(session.activationState.rawValue)"
                )
                // Cancel retry timer since we're activated
                self.activationRetryTimer?.invalidate()
                self.isActivationInProgress = false
                self.activationRetryCount = 0
                // Send any pending summary now that session is activated
                self.sendPendingSummaryIfNeeded()
                // Pick up the last plan the phone sent while we weren't running
                self.restoreFromReceivedContext()
#endif
            } else {
                self.isSessionActivated = false
                if let error = error {
#if os(iOS)
                    print(
                        "iOS: ❌ WCSession activation failed with error: \(error.localizedDescription)"
                    )
#endif
#if os(watchOS)
                    print(
                        "watchOS: ❌ WCSession activation failed with error: \(error.localizedDescription)"
                    )
                    print("watchOS: Full error: \(error)")
                    print(
                        "watchOS: Activation state: \(session.activationState.rawValue)"
                    )
                    print("watchOS: Troubleshooting:")
                    print(
                        "  - Is iPhone app running? (Required for watchOS activation)"
                    )
                    print(
                        "  - Is iOS companion app installed? \(session.isCompanionAppInstalled)"
                    )
                    print(
                        "  - SIMULATOR LIMITATION: WatchConnectivity has known issues in simulators"
                    )
                    print(
                        "  - Try: Restart both simulators, launch iOS app first, then Watch app"
                    )
                    print(
                        "  - Best: Test on physical devices for reliable behavior"
                    )
#endif
                } else {
#if os(iOS)
                    print(
                        "iOS: ❌ WCSession activation failed. State: \(stateDescription)"
                    )
#endif
#if os(watchOS)
                    print(
                        "watchOS: ❌ WCSession activation failed. State: \(stateDescription)"
                    )
                    print(
                        "watchOS: Activation state: \(session.activationState.rawValue)"
                    )
                    print("watchOS: Troubleshooting:")
                    print(
                        "  - Is iPhone app running? (Required for watchOS activation)"
                    )
                    print(
                        "  - Is iOS companion app installed? \(session.isCompanionAppInstalled)"
                    )
                    print(
                        "  - SIMULATOR LIMITATION: WatchConnectivity has known issues in simulators"
                    )
                    print(
                        "  - Try: Restart both simulators, launch iOS app first, then Watch app"
                    )
                    print(
                        "  - Best: Test on physical devices for reliable behavior"
                    )
#endif
                }
            }
        }
    }
    
#if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {
        print("iOS: WCSession became inactive")
        DispatchQueue.main.async {
            self.isSessionActivated = false
        }
    }
    
    func sessionDidDeactivate(_ session: WCSession) {
        print("iOS: WCSession deactivated, reactivating...")
        DispatchQueue.main.async {
            self.isSessionActivated = false
        }
        // Reactivate session
        session.activate()
    }
#endif
    
    // ========================================== MARK: - Receive Summary (iOS from watchOS) ==========================================
    
#if os(iOS)
    // Receive message from watchOS
    func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any]
    ) {
        print("iOS: Received message from watchOS")
        decodeAndStoreSummary(from: message)
    }
    
    // Receive message with reply handler
    func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        print("iOS: Received message from watchOS (with reply handler)")
        decodeAndStoreSummary(from: message)
        replyHandler(["status": "received"])
    }
    
    // Receive application context (older watch builds sent summaries this way)
    func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        print("iOS: Received application context from watchOS")
        decodeAndStoreSummary(from: applicationContext)
    }

    // Receive queued user info: the primary summary channel. Unlike
    // application context (latest value wins), every transfer is delivered,
    // in order, even after either app was terminated.
    func session(
        _ session: WCSession,
        didReceiveUserInfo userInfo: [String: Any] = [:]
    ) {
        print("iOS: Received user info from watchOS")
        decodeAndStoreSummary(from: userInfo)
    }
#endif
    
    /// Builds a RunningSummary from a WatchConnectivity payload.
    /// Returns nil when required fields (including the run id) are missing:
    /// a summary with an invented id can never match a planned run.
    static func decodeSummary(from dictionary: [String: Any]) -> RunningSummary? {
        let idString: String? = {
            if let s = dictionary["id"] as? String { return s }
            if let uuid = dictionary["id"] as? UUID { return uuid.uuidString }
            if let nsuuid = dictionary["id"] as? NSUUID { return nsuuid.uuidString }
            return nil
        }()

        func toDouble(_ value: Any?) -> Double? {
            if let d = value as? Double { return d }
            if let n = value as? NSNumber { return n.doubleValue }
            if let s = value as? String { return Double(s) }
            return nil
        }

        guard
            let id = idString,
            let totalTime = toDouble(dictionary["totalTime"]),
            let totalDistance = toDouble(dictionary["totalDistance"]),
            let averageHeartRate = toDouble(dictionary["averageHeartRate"]),
            let averagePace = toDouble(dictionary["averagePace"])
        else {
            return nil
        }

        var zoneDuration: [Int: Double] = [:]
        if let raw = dictionary["zoneDuration"] as? [String: Any] {
            for (k, v) in raw {
                if let keyInt = Int(k), let val = toDouble(v) {
                    zoneDuration[keyInt] = val
                }
            }
        }
        // Ensure all expected zones exist (1...5) even if missing
        for zone in 1...5 {
            zoneDuration[zone] = zoneDuration[zone] ?? 0
        }

        let startDate = toDouble(dictionary["startDate"])
            .map { Date(timeIntervalSince1970: $0) }

        return RunningSummary(
            id: id,
            totalTime: totalTime,
            totalDistance: totalDistance,
            averageHeartRate: averageHeartRate,
            averagePace: averagePace,
            zoneDuration: zoneDuration,
            startDate: startDate
        )
    }

    /// The dictionary the watch sends; inverse of `decodeSummary(from:)`.
    static func encodeSummary(_ summary: RunningSummary) -> [String: Any] {
        // WatchConnectivity needs String keys
        let stringKeyZones = summary.zoneDuration.reduce(into: [String: Double]()) { result, pair in
            result["\(pair.key)"] = pair.value
        }
        var data: [String: Any] = [
            "type": "summary",
            "id": summary.id,
            "totalTime": summary.totalTime,
            "totalDistance": summary.totalDistance,
            "averageHeartRate": summary.averageHeartRate,
            "averagePace": summary.averagePace,
            "zoneDuration": stringKeyZones
        ]
        if let start = summary.startDate {
            data["startDate"] = start.timeIntervalSince1970
        }
        return data
    }

    private func decodeAndStoreSummary(from dictionary: [String: Any]) {
        print("📱 iOS: decodeAndStoreSummary received keys:", dictionary.keys)
        guard let summary = Self.decodeSummary(from: dictionary) else {
            print("📱 iOS: ❌ Failed to decode summary:", dictionary)
            return
        }

        // MARK: - Store + Apply
        DispatchQueue.main.async {
            self.summary = summary
            print("📱 iOS: ✅ Summary stored:", summary)
            
#if os(iOS)
            if let planSession = self.planSession {
                print("📱 iOS: Applying summary to PlanSessionStore")
                planSession.apply(summary: summary)
            } else {
                print("📱 iOS: ⚠️ No PlanSessionStore attached, summary not applied")
            }
#endif
        }
    }
    
    private func decodeAndStorePlan(from dictionary: [String: Any]) {
        // Handle UUID as String (since Dictionary can't store UUID directly)
        var id: UUID
        if let idString = dictionary["id"] as? String {
            id = UUID(uuidString: idString) ?? UUID()
        } else if let idUUID = dictionary["id"] as? UUID {
            id = idUUID
        } else {
            id = UUID()
        }
        
        // Decode values safely
        guard let date = dictionary["date"] as? Date,
              let name = dictionary["name"] as? String,
              let kindRaw = dictionary["kind"] as? String,
              let kind = RunKind(rawValue: kindRaw),
              let targetDuration = dictionary["targetDuration"] as? Int,
              let targetDistance = dictionary["targetDistance"] as? Double,
              let hrZoneRaw = dictionary["targetHRZone"] as? Int,
              let targetHRZone = HRZone(rawValue: hrZoneRaw),
              let recPace = dictionary["recPace"] as? String
        else {
#if os(watchOS)
            print(
                "watchOS: Failed to decode Running Plan from dictionary. Keys: \(dictionary.keys)"
            )
#endif
#if os(iOS)
            print(
                "iOS: Failed to decode Running Plan from dictionary. Keys: \(dictionary.keys)"
            )
#endif
            return
        }
        
        // Decode optional userMaxHR
        let userMaxHR = dictionary["userMaxHR"] as? Double ?? 190.0
        
        let decodedPlan = RunningPlan(
            id: id.uuidString,
            date: date,
            name: name,
            kind: kind,
            targetDuration: targetDuration,
            targetDistance: targetDistance,
            targetHRZone: targetHRZone,
            recPace: recPace,
            userMaxHR: userMaxHR
        )
        
        DispatchQueue.main.async {
            self.plan = decodedPlan
#if os(watchOS)
            if let data = try? JSONEncoder().encode(decodedPlan) {
                UserDefaults.standard.set(data, forKey: Self.lastPlanKey)
            }
            print(
                "watchOS: Successfully decoded and stored PlanTest. Name: \(decodedPlan.name), Target Distance: \(decodedPlan.targetDistance)km"
            )
#endif
        }
    }
    
    // ========================================== MARK: - Send Summary (watchOS to iOS) ==========================================
    
#if os(watchOS)
    func sendSummaryToiOS(summary: RunningSummary) {
        markRunCompleted(summary.id)
        sendSummaryData(summary: summary)
    }
    
    private static let pendingSummariesKey = "coursa.watch.pendingSummaries"

    private func sendSummaryData(summary: RunningSummary) {
        guard session.activationState == .activated else {
            print("watchOS: Session not activated (state \(session.activationState.rawValue)). Saving summary to send later.")
            Self.persistPending(summary)
            return
        }

        // transferUserInfo is queued by the system and delivered even if the
        // iPhone is unreachable or either app is terminated. Application
        // context only keeps the latest value, so two runs finished offline
        // used to lose the first one.
        let data = Self.encodeSummary(summary)
        session.transferUserInfo(data)
        print("watchOS: ✅ Summary queued via transferUserInfo (reachable: \(session.isReachable))")
    }

    /// Summaries that couldn't be queued yet survive an app restart.
    private static func persistPending(_ summary: RunningSummary) {
        var pending = loadPending()
        pending.removeAll { $0.id == summary.id }
        pending.append(summary)
        if let data = try? JSONEncoder().encode(pending) {
            UserDefaults.standard.set(data, forKey: pendingSummariesKey)
        }
    }

    private static func loadPending() -> [RunningSummary] {
        guard let data = UserDefaults.standard.data(forKey: pendingSummariesKey),
              let list = try? JSONDecoder().decode([RunningSummary].self, from: data)
        else { return [] }
        return list
    }

    private func sendPendingSummaryIfNeeded() {
        guard session.activationState == .activated else { return }
        let pending = Self.loadPending()
        guard !pending.isEmpty else { return }
        print("watchOS: Sending \(pending.count) pending summary(ies) now that session is activated...")
        UserDefaults.standard.removeObject(forKey: Self.pendingSummariesKey)
        pending.forEach { sendSummaryData(summary: $0) }
    }
#endif
    
    // ========================================== MARK: - Send Plan & Start Command (iOS) ==========================================
#if os(iOS)
    func sendPlanToWatchOS(plan: RunningPlan) {
        // Queue plan regardless of activation
        pendingRunningPlan = plan
        trySendPendingPlanAndCommand()
    }
    
    func sendStartCommandToWatchOS(plan: RunningPlan) {
        pendingStartCommand = plan.id
        pendingRunningPlan = plan
        trySendPendingPlanAndCommand()
    }
    
    private func trySendPendingPlanAndCommand() {
        guard session.activationState == .activated else {
            print("iOS: Session not activated yet. Pending plan/start command queued.")
            return
        }
        
        if let plan = pendingRunningPlan {
            sendRunningPlanData(plan: plan)
            pendingRunningPlan = nil
        }
        
        if let planID = pendingStartCommand {
            sendStartWorkoutCommand(planID: planID)
            pendingStartCommand = nil
        }
        
        if let plan = pendingOpenPlanDetailsCommand {
            sendOpenPlanDetailsCommand(plan: plan)
            pendingOpenPlanDetailsCommand = nil
        }
    }
    
    func sendOpenPlanDetailsCommand(plan: RunningPlan) {
        // Queue command if not activated
        guard session.activationState == .activated else {
            print("iOS: Session not activated. Queueing open plan details command.")
            pendingOpenPlanDetailsCommand = plan
            return
        }
        
        let data: [String: Any] = [
            "command": "openPlanDetails",
            "planId": plan.id
        ]
        
        print("iOS: Sending open plan details command for plan: \(plan.name)")
        session.sendMessage(data, replyHandler: nil) { error in
            print("iOS: Error sending open plan details command: \(error.localizedDescription)")
        }
    }
    
    private func sendRunningPlanData(plan: RunningPlan) {
        if session.delegate == nil {
            print("iOS: ⚠️ Session had no delegate. Re-assigning self.")
            session.delegate = self
        }
        
        // Ensure session is activated before we try anything
        if session.activationState != .activated {
            print("iOS: ⚠️ Session not activated. Reactivating...")
            session.activate()
            pendingRunningPlan = plan
            return
        }
        
        var finalMaxHR: Double = 190.0
            if let storedHR = plan.userMaxHR {
                finalMaxHR = storedHR
            } else if let onboarding = OnboardingStore.load() {
                // Recalculate if missing from the plan object
                finalMaxHR = TRIMP.maxHeartRate(fromAge: onboarding.personalInfo.age)
            }
        
        let data: [String: Any] = [
            "id": plan.id,
            "date": plan.date,
            "name": plan.name,
            "kind": plan.kind?.rawValue ?? 0,
            "targetDuration": plan.targetDuration ?? 0,
            "targetDistance": plan.targetDistance ?? 0.0,
            "targetHRZone": plan.targetHRZone?.rawValue ?? 0,
            "recPace": plan.recPace ?? "",
            "timestamp": Date().timeIntervalSince1970,
            "userMaxHR": finalMaxHR
        ]
        
        // 2. Send Strategy: Fast (Message) -> Fallback (Context)
        if session.isReachable {
            print("iOS: 📡 Watch is Reachable. Sending via sendMessage...")
            
            session.sendMessage(data, replyHandler: { reply in
                print("iOS: ✅ Plan sent. Reply: \(reply)")
                self.pendingRunningPlan = nil
            }, errorHandler: { error in
                print("iOS: ⚠️ sendMessage failed: \(error.localizedDescription). Falling back to background transfer.")
                self.forceBackgroundTransfer(data: data, plan: plan)
            })
        } else {
            print("iOS: ⚠️ Watch not reachable. Sending via ApplicationContext immediately.")
            forceBackgroundTransfer(data: data, plan: plan)
        }
    }
    
    // Helper for the fallback
    private func forceBackgroundTransfer(data: [String: Any], plan: RunningPlan) {
        // Double check delegate again just in case
        if session.delegate == nil { session.delegate = self }
        
        do {
            try session.updateApplicationContext(data)
            print("iOS: ✅ Plan queued in ApplicationContext")
            self.pendingRunningPlan = nil
        } catch {
            print("iOS: ❌ CRITICAL: Background send failed: \(error.localizedDescription)")
            self.pendingRunningPlan = plan
        }
    }
    
    
    func sendStartWorkoutCommand(planID: String) {
        guard session.activationState == .activated else {
            print("iOS: Cannot send start command - session not activated")
            pendingStartCommand = planID
            return
        }
        
        let message: [String: Any] = [
            "command": "startWorkout",
            "planID": planID
        ]
        
        if session.isReachable {
            print("iOS: 📡 Sending startWorkout command to Watch")
            session.sendMessage(message, replyHandler: nil) { error in
                print("iOS: ❌ Failed to send start command: \(error.localizedDescription)")
                self.pendingStartCommand = planID
            }
        } else {
            print("iOS: ⚠️ Watch not reachable. Start command queued.")
            pendingStartCommand = planID
        }
    }
    
    func sendStopWorkoutCommand() {
        // 1. Safety Check: Ensure session is valid
        if session.delegate == nil {
            session.delegate = self
        }
        
        guard session.activationState == .activated else {
            print("iOS: ⚠️ Cannot send stop command - Session not activated.")
            return
        }
        
        // 2. Prepare Payload
        // We add a timestamp to ensure every stop command looks "new" to the system
        let message: [String: Any] = [
            "command": "stopWorkout",
            "timestamp": Date().timeIntervalSince1970
        ]
        
        print("iOS: 🛑 Preparing to send stop command...")
        
        // 3. Attempt Immediate Send (Best for when user is looking at watch)
        if session.isReachable {
            session.sendMessage(message, replyHandler: { reply in
                print("iOS: ✅ Stop command received by Watch. Reply: \(reply)")
            }, errorHandler: { error in
                print("iOS: ⚠️ sendMessage failed (\(error.localizedDescription)). Falling back to background context.")
                self.sendStopViaBackground(message: message)
            })
        } else {
            // 4. Fallback (Watch screen is off / app in background)
            print("iOS: ⚠️ Watch not reachable. Sending stop command via ApplicationContext.")
            sendStopViaBackground(message: message)
        }
    }
    
    // Helper for background transfer
    private func sendStopViaBackground(message: [String: Any]) {
        do {
            try session.updateApplicationContext(message)
            print("iOS: ✅ Stop command queued in ApplicationContext (Will execute immediately upon Watch wake).")
        } catch {
            print("iOS: ❌ CRITICAL: Failed to send stop command: \(error.localizedDescription)")
        }
    }
    
    // Call this whenever activation completes
    private func sendPendingRunningPlanIfNeeded() {
        trySendPendingPlanAndCommand()
    }
    
    private func sendPendingStartCommandIfNeeded() {
        trySendPendingPlanAndCommand()
    }
#endif
    
    
    
#if os(watchOS)
    
    // MARK: - Receive plain message (no reply)
    func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any]
    ) {
        print("watchOS: 📩 Received message from iOS")
        handleIncomingData(message)
    }
    
    
    // MARK: - Receive message with reply
    func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String : Any]) -> Void
    ) {
        print("watchOS: 📩 Received message from iOS (with reply handler)")
        handleIncomingData(message)
        replyHandler(["status": "received"])
    }
    
    
    // MARK: - Receive application context
    func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String : Any]
    ) {
        print("watchOS: 📩 Received application context")
        handleIncomingData(applicationContext)
    }
    
    
    // MARK: - Receive queued user info (upcoming runs)
    func session(
        _ session: WCSession,
        didReceiveUserInfo userInfo: [String : Any]
    ) {
        print("watchOS: 📩 Received user info from iOS")
        handleIncomingData(userInfo)
    }

    /// The application context survives app launches: read the last plan
    /// from it, but never act on an old command (it could start a workout).
    func restoreFromReceivedContext() {
        let context = session.receivedApplicationContext
        guard !context.isEmpty, context["command"] == nil else { return }
        handleIncomingData(context)
    }

    private func restorePersistedPlans() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.scheduleKey),
           let runs = try? JSONDecoder().decode([RunningPlan].self, from: data) {
            schedule = runs
        }
        if let data = defaults.data(forKey: Self.lastPlanKey),
           let saved = try? JSONDecoder().decode(RunningPlan.self, from: data) {
            plan = saved
        }
        completedRunIDs = Set(defaults.stringArray(forKey: Self.completedKey) ?? [])
    }

    private func storeSchedule(_ runs: [RunningPlan], sentAt: Date) {
        guard sentAt >= scheduleSentAt else { return }  // older list arrived late
        scheduleSentAt = sentAt
        DispatchQueue.main.async {
            self.schedule = runs
            if let data = try? JSONEncoder().encode(runs) {
                UserDefaults.standard.set(data, forKey: Self.scheduleKey)
            }
        }
    }

    func markRunCompleted(_ id: String) {
        DispatchQueue.main.async {
            self.completedRunIDs.insert(id)
            // keep it small: only ids still in the schedule (+ this one)
            let keep = Set(self.schedule.map(\.id)).union([id])
            self.completedRunIDs.formIntersection(keep)
            UserDefaults.standard.set(Array(self.completedRunIDs), forKey: Self.completedKey)
        }
    }

    /// Today's run and the next ones, for the watch home screen.
    var todayPlan: RunningPlan? {
        WatchSchedule.todayPlan(direct: plan, schedule: schedule, completed: completedRunIDs)
    }

    var upcomingPlans: [RunningPlan] {
        WatchSchedule.upcoming(schedule: schedule, completed: completedRunIDs, excluding: todayPlan?.id)
    }

    private func handleIncomingData(_ data: [String: Any]) {

        if let received = WatchSchedule.decode(data) {
            storeSchedule(received.runs, sentAt: received.sentAt)
            return
        }
        
        // 1. Check for Commands
        if let command = data["command"] as? String {
            
            if command == "startWorkout", let planID = data["planID"] as? String {
                print("watchOS: ▶️ Forwarding start command to WorkoutManager")
                WorkoutManager.shared.receiveStartCommand(planID: planID)
                return
            }
            
            if command == "stopWorkout" {
                print("watchOS: 🛑 Forwarding stop command to WorkoutManager")
                WorkoutManager.shared.endWorkout()
                
                return
            }
            
            if command == "openPlanDetails", let planId = data["planId"] as? String {
                print("watchOS: Handling openPlanDetails command for \(planId)")
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: Notification.Name("OpenPlanDetails"),
                        object: nil,
                        userInfo: ["planId": planId]
                    )
                }
            }
        }
        
        decodeAndStorePlan(from: data)
    }
#endif
    
}
