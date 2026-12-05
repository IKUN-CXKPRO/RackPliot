// SPDX-License-Identifier: Apache-2.0
//
//  RackPilotCommands.swift
//  RackPilot
//
//  Menu bar commands.
//

import SwiftUI

struct RackPilotCommands: Commands {
    let environment: AppEnvironment
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建连接") {
                NotificationCenter.default.post(name: .rackPilotNewConnection, object: nil)
            }
            .keyboardShortcut("n", modifiers: [.command])
        }

        CommandMenu("服务器") {
            Button("刷新摘要") {
                Task { await environment.refreshSummary() }
            }
            .keyboardShortcut("r", modifiers: [.command])
            .disabled(!environment.isConnected)

            Button("虚拟控制台") {
                openWindow(id: "console")
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .disabled(!environment.isConnected)

            Divider()

            Button("断开连接") {
                Task { await environment.disconnect() }
            }
            .disabled(!environment.isConnected)
        }
    }
}

extension Notification.Name {
    static let rackPilotNewConnection = Notification.Name("rackpilot.newConnection")
}
