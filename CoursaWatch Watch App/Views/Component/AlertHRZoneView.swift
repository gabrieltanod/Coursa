//
//  AlertHRZoneView.swift
//  Coursa
//
//  Created by Chairal Octavyanz on 07/11/25.
//

import Foundation
import SwiftUI

struct AlertHRZoneView: View {
    /// Highest zone the current run allows (2 for easy runs, 3 tempo, 4 intervals).
    var ceiling: Int = 2
    /// Recommended Zone 2 pace from the phone, e.g. "7:30/km".
    var recommendedPace: String? = nil

    private var hint: String {
        if ceiling <= 2, let pace = recommendedPace, !pace.isEmpty {
            return "Keep your pace around \(pace)"
        }
        return "Ease off to get back to Zone \(ceiling)"
    }

    var body: some View {
        VStack{
            Image("icon-heart.fill")
                .resizable()
                .foregroundColor(Color.red)
                .frame(maxWidth: 44, maxHeight: 40)
            
            Text("Above Zone \(ceiling)!")
                .foregroundColor(Color.red)
                .font(.title3.bold())
            
            Text(hint)
                .foregroundColor(Color.white)
                .font(.caption.bold())
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color("app"))
        .ignoresSafeArea()
    }
}

#Preview {
    AlertHRZoneView(ceiling: 2, recommendedPace: "7:30/km")
}
