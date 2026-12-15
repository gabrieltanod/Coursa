//
//  PlanStore.swift
//  Coursa
//
//  Created by Gabriel Tanod on 11/11/25.
//
//  Summary
//  -------
//  Minimal persistence for GeneratedPlan using UserDefaults.
//  Keeps v1 lightweight and easy to migrate later.
//
//  Responsibilities
//  ----------------
//  - load()/save() of GeneratedPlan as JSON.
//  - No migration logic yet (v1 lightweight).
//  - Isolated behind PlanStore protocol for future SwiftData.
//

import Foundation

protocol PlanStore {
    func load() -> GeneratedPlan?
    func save(_ plan: GeneratedPlan)
}

/// Simple persistence using UserDefaults for now.
/// Replace with file-based / CloudKit / whatever later.
final class UserDefaultsPlanStore: PlanStore {
    static let shared = UserDefaultsPlanStore()
    static let key = "coursa.generatedPlan"
    /// Prefix for copies of plan data that could not be decoded.
    /// A decode failure used to return nil, which made the app generate a
    /// fresh plan and overwrite the user's history. The raw bytes are now
    /// copied here first so the history can still be recovered.
    static let backupKeyPrefix = "coursa.generatedPlan.undecodable."

    private let defaults: UserDefaults
    private var key: String { Self.key }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> GeneratedPlan? {
        guard let data = defaults.data(forKey: key) else {
            print("[UserDefaultsPlanStore] load(): no data for key \(key)")
            return nil
        }
        do {
            let plan = try JSONDecoder().decode(GeneratedPlan.self, from: data)
            print("[UserDefaultsPlanStore] load(): decoded plan with \(plan.runs.count) runs")
            return plan
        } catch {
            print("[UserDefaultsPlanStore] load(): decode failed – \(error)")
            backUpUndecodable(data)
            return nil
        }
    }

    func save(_ plan: GeneratedPlan) {
        do {
            let data = try JSONEncoder().encode(plan)
            defaults.set(data, forKey: key)
            print("[UserDefaultsPlanStore] save(): saved plan with \(plan.runs.count) runs")
        } catch {
            print("[UserDefaultsPlanStore] save(): encode failed – \(error)")
        }
    }

    /// Keys of all backed-up undecodable plan blobs (oldest first).
    func undecodableBackupKeys() -> [String] {
        defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(Self.backupKeyPrefix) }
            .sorted()
    }

    private func backUpUndecodable(_ data: Data) {
        // Don't pile up identical copies if load() is called repeatedly.
        let alreadyBackedUp = undecodableBackupKeys().contains {
            defaults.data(forKey: $0) == data
        }
        guard !alreadyBackedUp else { return }
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        defaults.set(data, forKey: Self.backupKeyPrefix + String(stamp))
        print("[UserDefaultsPlanStore] backed up undecodable plan data (\(data.count) bytes)")
    }
}
