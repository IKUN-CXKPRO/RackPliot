// SPDX-License-Identifier: Apache-2.0

import Foundation

struct AlertPolicy: Identifiable, Sendable, Equatable {
    var id: String
    var eventID: String
    var category: String
    var severity: String
    var name: String
    var subcategory: String
    var action: String
    var notifications: Set<String>
    var permittedActions: [String]
    var permittedNotifications: [String]
    var recurrence: Int?

    var descriptor: String { "idrac.alert.\(category).\(subcategory.lowercased()).\(severity)" }

    static func parse(_ text: String) -> [AlertPolicy] {
        var result: [AlertPolicy] = []
        var block: [String: String] = [:]
        var identifier = ""
        func append() {
            guard let category = block["category"], let severity = block["severity"],
                  let subcategory = block["Sub-Category"], let eventID = block["Event ID"] else { return }
            func list(_ key: String) -> [String] {
                (block[key] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                    .filter { !$0.isEmpty && $0 != "none" }
            }
            let recurrence = block["Recurrence"].map { Int($0.split(separator: " ").first ?? "") ?? 0 }
            result.append(AlertPolicy(id: identifier, eventID: eventID, category: category.lowercased(),
                                      severity: severity.lowercased(), name: block["Sub-Cat Desc"] ?? subcategory,
                                      subcategory: subcategory, action: (block["Filter Actions"] ?? "none").lowercased(),
                                      notifications: Set(list("Notifications")), permittedActions: list("Permitted Filter Actions"),
                                      permittedNotifications: list("Permitted Notifications"), recurrence: recurrence))
        }
        for line in text.components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("[idrac.alert."), line.hasSuffix("]") {
                append(); block = [:]; identifier = String(line.dropFirst().dropLast())
            } else if let index = line.firstIndex(of: "=") {
                block[line[..<index].trimmingCharacters(in: .whitespaces)] = line[line.index(after: index)...].trimmingCharacters(in: .whitespaces)
            }
        }
        append()
        return result
    }
}

/// Quotes one argument for the SSH shell. Identifiers are additionally allowlisted.
enum RACADMArgument {
    static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    static func isIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil
    }
}

extension iDRACService {
    func alertPolicies() async throws -> [AlertPolicy] {
        let text = try await racadmExecute("eventfilters get -c idrac.alert.all")
        let records = AlertPolicy.parse(text)
        guard !records.isEmpty else { throw RackPilotError.decoding("未读取到有效的事件过滤记录。") }
        return records
    }

    func updateAlertPolicy(_ policy: AlertPolicy) async throws {
        guard RACADMArgument.isIdentifier(policy.descriptor) else { throw RackPilotError.invalidURL("事件描述符") }
        let current = try await racadmExecute("eventfilters get -c \(policy.descriptor)")
        guard let original = AlertPolicy.parse(current).first(where: { $0.eventID == policy.eventID }),
              policy.action == "none" || original.permittedActions.contains(policy.action),
              policy.notifications.isSubset(of: Set(original.permittedNotifications)),
              policy.recurrence == nil || (original.recurrence != nil && (0...365).contains(policy.recurrence!)) else {
            throw RackPilotError.unsupported("事件策略已变化或所选操作不受设备支持，请刷新后重试。")
        }
        let notification = policy.notifications.isEmpty ? "none" : policy.notifications.sorted().joined(separator: ",")
        var command = "eventfilters set -c \(policy.descriptor) -a \(policy.action) -n \(notification)"
        if let recurrence = policy.recurrence { command += " -r \(recurrence)" }
        _ = try await racadmExecute(command)
        let reread = try await racadmExecute("eventfilters get -c \(policy.descriptor)")
        guard let actual = AlertPolicy.parse(reread).first(where: { $0.eventID == policy.eventID }),
              actual.action == policy.action, actual.notifications == policy.notifications,
              policy.recurrence == nil || actual.recurrence == policy.recurrence else {
            throw RackPilotError.operationFailed("事件策略已提交，但重新读取的结果不一致。请刷新核对。")
        }
    }

    func alertEnabled() async throws -> Bool {
        let attributes = try await racadmConfig(group: "iDRAC.IPMILan")
        guard let value = attributes.first(where: { $0.key == "AlertEnable" })?.value else {
            throw RackPilotError.decoding("警报开关缺失。")
        }
        return value.lowercased() == "enabled"
    }

    func setAlertEnabled(_ enabled: Bool) async throws {
        _ = try await racadmExecute("set iDRAC.IPMILan.AlertEnable \(enabled ? "Enabled" : "Disabled")")
        guard try await alertEnabled() == enabled else { throw RackPilotError.operationFailed("警报开关回读不一致。") }
    }

    enum AlertTest: Sendable {
        case email(Int), snmp(Int), event(String)
        var command: String? {
            switch self {
            case let .email(index): return (1...4).contains(index) ? "testemail -i \(index)" : nil
            case let .snmp(index): return (1...8).contains(index) ? "testtrap -i \(index)" : nil
            case let .event(message):
                guard message.range(of: "^[A-Za-z]{3}[0-9]{3,6}$", options: .regularExpression) != nil else { return nil }
                return "eventfilters test -i \(message.uppercased())"
            }
        }
    }

    func testAlert(_ test: AlertTest) async throws -> String {
        guard let command = test.command else { throw RackPilotError.unsupported("测试目标或消息 ID 无效。") }
        return try await racadmExecute(command)
    }
}
