// SPDX-License-Identifier: Apache-2.0
//
//  RedfishResource.swift
//  RackPilot
//
//  Generic Redfish resource wrappers plus the small set of typed projections the
//  UI needs. Everything else stays as `JSONValue` so unknown/optional fields from
//  the real device are never silently dropped.
//

import Foundation

/// A single Redfish resource: its `@odata.id` plus the raw payload.
struct RedfishResource: Identifiable, Hashable, Sendable {
    var path: String
    var json: JSONValue

    var id: String { path }

    var odataType: String? { json.string(at: "@odata.type") }
    var name: String? { json.string(at: "Name") }
    var descriptionText: String? { json.string(at: "Description") }

    // MARK: Status

    var health: HealthState { HealthState(raw: json.string(at: "Status.Health")) }
    var healthRollup: HealthState { HealthState(raw: json.string(at: "Status.HealthRollup")) }
    var state: String? { json.string(at: "Status.State") }

    // MARK: Links & actions

    /// Child links (`{"@odata.id": ...}` values, including collection members).
    var childLinks: [String] {
        var result: [String] = []
        if let members = json["Members"]?.arrayValue {
            result.append(contentsOf: members.compactMap(\.odataID))
        }
        for (key, value) in json.objectValue ?? [:] where !key.hasPrefix("@") {
            if let id = value.odataID, !result.contains(id) { result.append(id) }
        }
        return result
    }

    /// Action targets keyed by action name, e.g. `#ComputerSystem.Reset`.
    var actions: [String: RedfishAction] {
        var result: [String: RedfishAction] = [:]
        guard let actionsObject = json["Actions"]?.objectValue else { return result }
        for (name, body) in actionsObject {
            if name == "Oem" {
                for (oemName, oemBody) in body.objectValue ?? [:] {
                    if let action = RedfishAction(name: oemName, json: oemBody) {
                        result["Oem." + oemName] = action
                    }
                }
            } else if let action = RedfishAction(name: name, json: body) {
                result[name] = action
            }
        }
        return result
    }

    func action(named name: String) -> RedfishAction? {
        actions[name] ?? actions.values.first { $0.name == name || $0.name.hasSuffix(name) }
    }

    /// `@Redfish.Settings` descriptor, when the resource supports deferred apply.
    var settings: RedfishSettings? {
        guard let object = json["@Redfish.Settings"] else { return nil }
        return RedfishSettings(json: object)
    }

    /// Properties that declare `@Redfish.AllowableValues`.
    var allowableValues: [String: [String]] {
        var result: [String: [String]] = [:]
        for (key, value) in json.objectValue ?? [:] where key.hasSuffix("@Redfish.AllowableValues") {
            let property = String(key.dropLast("@Redfish.AllowableValues".count))
            result[property] = value.arrayValue?.compactMap(\.stringValue) ?? []
        }
        return result
    }
}

/// A Redfish action (`Actions` entry) with its target and allowable values.
struct RedfishAction: Hashable, Sendable {
    var name: String
    var target: String?
    var allowable: [String: [String]]

    init?(name: String, json: JSONValue) {
        guard let object = json.objectValue else { return nil }
        self.name = name
        self.target = object["target"]?.stringValue
        var allowed: [String: [String]] = [:]
        for (key, value) in object where key.hasSuffix("@Redfish.AllowableValues") {
            let property = String(key.dropLast("@Redfish.AllowableValues".count))
            allowed[property] = value.arrayValue?.compactMap(\.stringValue) ?? []
        }
        self.allowable = allowed
    }

    func allowableValues(for property: String) -> [String] {
        allowable[property] ?? allowable["\(property)@Redfish.AllowableValues"] ?? []
    }

    /// Short display name: `#ComputerSystem.Reset` → `ComputerSystem.Reset`.
    var displayName: String {
        var value = name
        if value.hasPrefix("#") { value.removeFirst() }
        if let hash = value.lastIndex(of: "#") {
            value = String(value[value.index(after: hash)...])
        }
        return value
    }
}

/// Deferred-apply settings descriptor.
struct RedfishSettings: Hashable, Sendable {
    var settingsObjectPath: String?
    var supportedApplyTimes: [String]

    init(json: JSONValue) {
        settingsObjectPath = json.string(at: "SettingsObject.@odata.id")
        supportedApplyTimes = json["SupportedApplyTimes"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }
}

/// A Redfish collection.
struct RedfishCollection: Sendable {
    var path: String
    var members: [String]
    var count: Int

    init(path: String, json: JSONValue) {
        self.path = path
        self.members = json["Members"]?.arrayValue?.compactMap(\.odataID) ?? []
        self.count = json.int(at: "Members@odata.count") ?? members.count
    }
}

/// Normalized health state used by badges and rollups.
enum HealthState: String, Sendable, CaseIterable {
    case ok
    case warning
    case critical
    case unknown

    init(raw: String?) {
        switch raw?.lowercased() {
        case "ok": self = .ok
        case "warning", "degraded": self = .warning
        case "critical", "failed", "fault": self = .critical
        default: self = .unknown
        }
    }

    var label: String {
        switch self {
        case .ok: return "正常"
        case .warning: return "警告"
        case .critical: return "严重"
        case .unknown: return "未知"
        }
    }

    /// Ranking used when rolling several states into one.
    var severity: Int {
        switch self {
        case .ok: return 0
        case .unknown: return 1
        case .warning: return 2
        case .critical: return 3
        }
    }

    static func rollup(_ states: [HealthState]) -> HealthState {
        states.max(by: { $0.severity < $1.severity }) ?? .unknown
    }
}

/// A member of a log service (SEL / Lifecycle log).
struct LogEntry: Identifiable, Hashable, Sendable {
    var id: String
    var created: Date?
    var createdRaw: String?
    var message: String
    var messageID: String?
    var severity: String?
    var entryType: String?
    var sensorNumber: Int?
    var raw: JSONValue

    init(json: JSONValue, fallbackID: String) {
        id = json.string(at: "Id") ?? fallbackID
        createdRaw = json.string(at: "Created")
        created = LogEntry.parseDate(createdRaw ?? "")
        message = json.string(at: "Message") ?? json.string(at: "Description") ?? ""
        messageID = json.string(at: "MessageId")
        severity = json.string(at: "Severity") ?? json.string(at: "EntryCode")
        entryType = json.string(at: "EntryType")
        sensorNumber = json.int(at: "SensorNumber")
        raw = json
    }

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZZZZZ"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// iDRAC7 sometimes emits offsets without a colon (`-0600`); try both.
    static func parseDate(_ raw: String) -> Date? {
        if let date = dateFormatter.date(from: raw) { return date }
        let fallback = DateFormatter()
        fallback.locale = Locale(identifier: "en_US_POSIX")
        fallback.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return fallback.date(from: raw)
    }
}
