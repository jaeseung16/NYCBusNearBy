//
//  ShowFavoritesIntent.swift
//  NYCBusNearby
//

import AppIntents

/// Opens the app to the list of favorite stops.
struct ShowFavoritesIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Favorite Stops"
    static let description = IntentDescription("Opens NYC Buses Near Me to your favorite stops.")
    static let supportedModes: IntentModes = .foreground

    @Dependency private var viewModel: ViewModel

    @MainActor
    func perform() async throws -> some IntentResult {
        // ContentView turns on the favorites filter and goes back to the list.
        viewModel.requestedFavoritesOnly = true
        return .result()
    }
}
