//
//  ButtonControlView.swift
//  WatchTestCoursa Watch App
//
//  Created by Chairal Octavyanz on 25/10/25.
//

import SwiftUI

enum RunningType: String, CaseIterable, Codable {
    case easyRun
    case mafTraining
    case longRun
    case tempo
    case intervals
    
    var displayName: String {
        switch self {
        case .easyRun: return "Easy Run"
        case .mafTraining: return "MAF Training"
        case .longRun: return "Long Run"
        case .tempo: return "Tempo Run"
        case .intervals: return "Interval Run"
        }
    }

    /// Hard sessions are prescribed by time, not distance.
    var isQuality: Bool { self == .tempo || self == .intervals }
    
    var displayGradient: LinearGradient {
        let colors: [Color]
        switch self {
        case .easyRun:
            colors = [Color("er1"), Color("er2")]
        case .mafTraining:
            colors = [Color("maf1"), Color("maf2")]
        case .longRun:
            colors = [Color("lr1"), Color("lr2")]
        case .tempo:
            colors = [Color("accentSecondary"), Color("wod3-2")]
        case .intervals:
            colors = [Color("wod3-1"), Color("wod3-2")]
        }
          
        return LinearGradient(
            gradient: Gradient(stops: [
                .init(color: colors[0], location: 0.1556),
                .init(color: colors[1], location: 1.114)
            ]),
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
    
    var tagColorName: String {
        switch self {
        case .easyRun: return "er3"
        case .mafTraining: return "maf3"
        case .longRun: return "lr3"
        case .tempo, .intervals: return "destructive"
        }
    }
    
    init(from runKind: RunKind?) {
        switch runKind {
        case .easy: self = .easyRun
        case .maf: self = .mafTraining
        case .long: self = .longRun
        case .tempo: self = .tempo
        case .intervals: self = .intervals
        default: self = .easyRun
        }
    }
}

struct PlanCardView: View {
    
    let plan: RunningPlan
    
    var runningType: RunningType {
        RunningType(from: plan.kind)
    }
    
    var primaryTagText: String {
        switch runningType {
        case .mafTraining, .tempo, .intervals:
            return "\((formattedDurationText ?? "0 MIN"))"
        case .easyRun, .longRun:
            // No distance yet → show the duration instead of "0KM".
            if (plan.targetDistance ?? 0) <= 0, let duration = formattedDurationText { return duration }
            return "\(formattedTargetDistance)KM"
        }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(formatDate(plan.date))
                .font(.helveticaNeue(size: 13, weight: .regular))
                .foregroundColor(Color("primary"))
           
            Text(runningType.displayName)
                .font(.helveticaNeue(size: 20, weight: .bold))
                .foregroundColor(Color("primary"))
           
            HStack {
                Text(primaryTagText)
                    .font(.helveticaNeue(size: 14, weight: .regular))
                    .foregroundColor(Color("primary"))
               
                Spacer()
               
                Text("HR Zone \(plan.targetHRZone?.rawValue ?? 0)")
                    .font(.helveticaNeue(size: 14, weight: .regular))
                    .foregroundColor(Color("primary"))
            }
            .padding(6)
            .background(Color(runningType.tagColorName))
            .cornerRadius(8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(runningType.displayGradient)
        .cornerRadius(8)
    }
    
    // MARK: - Helpers
    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE, d MMM yy"
        return formatter.string(from: date)
    }
    
    var formattedTargetDistance: String {
        // One decimal under 10 km (4.5 km, not "5"), whole km above.
        let km = plan.targetDistance ?? 0
        return km < 10 ? String(format: "%.1f", km) : String(format: "%.0f", km)
    }
    
    private var formattedDurationText: String? {
        guard let durationSec = plan.targetDuration else { return nil }
        let minutes = Int(durationSec / 60)
        guard minutes > 0 else { return nil }
        return "\(minutes) MIN"
    }
}
