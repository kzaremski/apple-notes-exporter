//
//  AppUpdater.swift
//  Apple Notes Exporter
//
//  Copyright (C) 2026 Konstantin Zaremski
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with this program. If not, see <https://www.gnu.org/licenses/>.
//

import Combine
import Sparkle
import SwiftUI

/// Owns the Sparkle updater for the life of the app.
///
/// The feed URL (SUFeedURL) and the EdDSA public key (SUPublicEDKey) come
/// from Apple-Notes-Exporter-Info.plist. Sparkle asks the user on the second
/// launch whether to check automatically; the app menu's "Automatically Check
/// for Updates" item changes that answer later.
///
/// Sparkle is pinned below 2.10 because 2.10 raised its minimum to macOS 12
/// and this app still supports macOS 11.
@MainActor
final class AppUpdater: ObservableObject {
    @Published private(set) var canCheckForUpdates = false
    /// Mirrors Sparkle's own setting, which Sparkle stores in the app's
    /// defaults (SUEnableAutomaticChecks) and also changes from its prompt.
    @Published private(set) var automaticallyChecksForUpdates = false

    private let controller: SPUStandardUpdaterController

    /// - Parameter startingUpdater: false keeps Sparkle idle, which the app
    ///   uses when it is only hosting unit tests.
    init(startingUpdater: Bool) {
        controller = SPUStandardUpdaterController(
            startingUpdater: startingUpdater,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .assign(to: &$canCheckForUpdates)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: RunLoop.main)
            .assign(to: &$automaticallyChecksForUpdates)
    }

    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        controller.updater.automaticallyChecksForUpdates = enabled
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}

/// "Check for Updates..." item for the app menu.
struct CheckForUpdatesButton: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Button("Check for Updates...") {
            updater.checkForUpdates()
        }
        .disabled(!updater.canCheckForUpdates)
    }
}

/// Checkable "Automatically Check for Updates" item for the app menu.
struct AutomaticUpdatesToggle: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Toggle("Automatically Check for Updates", isOn: Binding(
            get: { updater.automaticallyChecksForUpdates },
            set: { updater.setAutomaticallyChecksForUpdates($0) }
        ))
    }
}
