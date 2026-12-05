// SPDX-License-Identifier: Apache-2.0
//
//  RackPilotApp.swift
//  RackPilot
//
//  Application entry point. Owns the single global `AppEnvironment` and the
//  main window plus the auxiliary Virtual Console window.
//

import SwiftUI

@main
struct RackPilotApp: App {
    @StateObject private var environment = AppEnvironment()

    var body: some Scene {
        WindowGroup("RackPilot") {
            RootView()
                .environmentObject(environment)
                .frame(minWidth: 1100, minHeight: 700)
        }
        .defaultSize(width: 1360, height: 860)
        .commands {
            RackPilotCommands(environment: environment)
        }

        WindowGroup("虚拟控制台", id: "console") {
            ConsoleWindowHost()
                .environmentObject(environment)
                .frame(minWidth: 900, minHeight: 640)
        }
        .defaultSize(width: 1280, height: 800)
        .commandsRemoved()

        Settings {
            SettingsScene()
                .environmentObject(environment)
        }
    }
}
