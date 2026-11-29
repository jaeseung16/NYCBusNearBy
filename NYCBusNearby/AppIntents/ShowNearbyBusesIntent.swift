//
//  ShowNearbyBusesIntent.swift
//  NYCBusNearby
//

import AppIntents

/// Opens the app, which shows the bus stops near the user.
///
/// It takes no parameters, so it works from Siri, Shortcuts, Spotlight, and the Action button
/// without the user having to know a stop name.
struct ShowNearbyBusesIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Nearby Buses"
    static let description = IntentDescription("Opens NYC Buses Near Me to the bus stops near you.")
    static let supportedModes: IntentModes = .foreground

    @Dependency private var viewModel: ViewModel

    @MainActor
    func perform() async throws -> some IntentResult {
        // ContentView turns off the favorites filter (which is saved between launches) and goes back to the list.
        // A cold launch downloads the feeds in `ViewModel.init`.
        viewModel.requestedFavoritesOnly = false
        return .result()
    }
}
