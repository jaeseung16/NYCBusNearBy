//
//  MTABusStopRowView.swift
//  NYCBusNearby
//
//  Created by Jae Seung Lee on 4/26/24.
//

import SwiftUI
import MapKit

struct BusStopRowView: View {
    
    private let distanceFormatStyle = Measurement<UnitLength>.FormatStyle(width: .abbreviated,
                                                                          usage: .asProvided,
                                                                          numberFormatStyle: .number.precision(.fractionLength(1)))
    
    /// The stop's name, or the favorite's nickname.
    var title: String
    var stopId: String
    /// `nil` when there's no location fix.
    var distance: Measurement<UnitLength>?
    var distanceUnit: DistanceUnit
    var isFavorite = false
    /// A favorite whose stop is no longer in the stop data.
    var isUnavailable = false
    /// Upcoming buses at the stop. `nil` when unknown: the live data hasn't loaded, or failed to.
    var arrivals: ArrivalSummary?
    
    /// How many buses are coming to a stop, and when the first one arrives.
    struct ArrivalSummary: Equatable {
        /// Buses not canceled and still to come, within the time window in the settings.
        let count: Int
        /// Minutes until the next bus, rounded down. `nil` when `count` is 0.
        let minutesToNext: Int?
    }
    
    private var isDimmed: Bool {
        isUnavailable || arrivals?.count == 0
    }
    
    var body: some View {
        HStack {
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
                    .accessibilityLabel("Favorite")
            }
            
            VStack(alignment: .leading) {
                Text(title)
                if let arrivals {
                    arrivalsView(arrivals)
                }
            }
            
            Spacer()
            
            VStack(alignment: .leading) {
                Text(stopId)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if isUnavailable {
                    Text("No longer served")
                        .font(.caption)
                } else if let distance {
                    Text(distance.converted(to: distanceUnit.unitLength), format: distanceFormatStyle)
                }
            }
        }
        .foregroundStyle(isDimmed ? .secondary : .primary)
        .accessibilityElement(children: .combine)
    }
    
    @ViewBuilder
    private func arrivalsView(_ arrivals: ArrivalSummary) -> some View {
        if arrivals.count == 0 {
            Text("No buses")
                .font(.caption)
        } else {
            let buses = arrivals.count == 1 ? "1 bus" : "\(arrivals.count) buses"
            let next = arrivals.minutesToNext.map { $0 < 1 ? "now" : "\($0) min" } ?? ""
            let spokenNext = arrivals.minutesToNext.map { $0 < 1 ? "next one now" : "next in \($0) minutes" } ?? ""
            Label("\(buses) · \(next)", systemImage: "bus.fill")
                .font(.caption)
                .labelStyle(ArrivalsLabelStyle())
                .accessibilityLabel("\(buses), \(spokenNext)")
        }
    }
}

/// A small tinted icon close to the text, for the arrivals line under the stop name.
private struct ArrivalsLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
                .foregroundStyle(.tint)
            configuration.title
        }
    }

}
