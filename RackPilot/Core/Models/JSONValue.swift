// SPDX-License-Identifier: Apache-2.0
//
//  JSONValue.swift
//  RackPilot
//
//  Dynamic JSON tree. iDRAC7 exposes a large, partially undocumented Redfish
//  surface, so most resources are handled as `JSONValue` and only the fields the
//  UI actually needs are projected into typed views.
//

import Foundation

indirect enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }

    // MARK: - Accessors

    subscript(key: String) -> JSONValue? {
        if case let .object(dictionary) = self { return dictionary[key] }
        return nil
    }

    subscript(index: Int) -> JSONValue? {
        if case let .array(items) = self, items.indices.contains(index) { return items[index] }
        return nil
    }

    var stringValue: String? {
        switch self {
        case let .string(value): return value
        case let .number(value):
            if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
            return String(value)
        case let .bool(value): return value ? "true" : "false"
        default: return nil
        }
    }

    var intValue: Int? {
        switch self {
        case let .number(value): return Int(value)
        case let .string(value): return Int(value)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case let .number(value): return value
        case let .string(value): return Double(value)
        default: return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case let .bool(value): return value
        case let .string(value):
            switch value.lowercased() {
            case "true", "enabled", "yes", "on", "1": return true
            case "false", "disabled", "no", "off", "0": return false
            default: return nil
            }
        case let .number(value): return value != 0
        default: return nil
        }
    }

    var arrayValue: [JSONValue]? {
        if case let .array(items) = self { return items }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case let .object(dictionary) = self { return dictionary }
        return nil
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// Follows a dotted key path, e.g. `"Status.Health"`.
    ///
    /// Redfish keys frequently contain dots themselves (`Members@odata.count`,
    /// `ResetType@Redfish.AllowableValues`), so an exact key match is tried first
    /// and only then the path is split into components.
    func value(at path: String) -> JSONValue? {
        if let direct = self[path] { return direct }
        var current: JSONValue? = self
        for component in path.split(separator: ".") {
            current = current?[String(component)]
        }
        return current
    }

    func string(at path: String) -> String? { value(at: path)?.stringValue }
    func int(at path: String) -> Int? { value(at: path)?.intValue }
    func double(at path: String) -> Double? { value(at: path)?.doubleValue }
    func bool(at path: String) -> Bool? { value(at: path)?.boolValue }

    /// `@odata.id` of this resource, when present.
    var odataID: String? { string(at: "@odata.id") }

    /// Flattens the object into display-ready `(key, value)` pairs, skipping
    /// OData bookkeeping keys and empty containers.
    func displayPairs(includeOData: Bool = false) -> [(String, String)] {
        guard case let .object(dictionary) = self else { return [] }
        return dictionary
            .filter { includeOData || !$0.key.hasPrefix("@") }
            .compactMap { key, value in
                guard let rendered = value.displayString else { return nil }
                return (key, rendered)
            }
            .sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }

    /// Compact single-line rendering suitable for tables and detail rows.
    var displayString: String? {
        switch self {
        case .null:
            return nil
        case let .bool(value):
            return value ? "是" : "否"
        case let .number(value):
            if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
            return String(format: "%g", value)
        case let .string(value):
            return value.isEmpty ? nil : value
        case let .array(items):
            let rendered = items.compactMap(\.displayString)
            return rendered.isEmpty ? nil : rendered.joined(separator: ", ")
        case let .object(dictionary):
            if let id = dictionary["@odata.id"]?.stringValue, dictionary.count <= 2 {
                return id
            }
            let rendered = dictionary
                .filter { !$0.key.hasPrefix("@") }
                .compactMap { key, value -> String? in
                    guard let text = value.displayString else { return nil }
                    return "\(key): \(text)"
                }
            return rendered.isEmpty ? nil : rendered.joined(separator: " · ")
        }
    }

    /// Converts back to a Foundation object for JSONSerialization-based requests.
    var foundationObject: Any {
        switch self {
        case .null: return NSNull()
        case let .bool(value): return value
        case let .number(value): return value
        case let .string(value): return value
        case let .array(items): return items.map(\.foundationObject)
        case let .object(dictionary): return dictionary.mapValues(\.foundationObject)
        }
    }

    static func from(foundation object: Any) -> JSONValue {
        switch object {
        case is NSNull: return .null
        case let value as Bool: return .bool(value)
        case let value as NSNumber: return .number(value.doubleValue)
        case let value as String: return .string(value)
        case let value as [Any]: return .array(value.map(JSONValue.from(foundation:)))
        case let value as [String: Any]: return .object(value.mapValues(JSONValue.from(foundation:)))
        default: return .null
        }
    }
}

extension JSONValue: ExpressibleByStringLiteral {
    init(stringLiteral value: String) { self = .string(value) }
}

extension JSONValue: ExpressibleByIntegerLiteral {
    init(integerLiteral value: Int) { self = .number(Double(value)) }
}

extension JSONValue: ExpressibleByBooleanLiteral {
    init(booleanLiteral value: Bool) { self = .bool(value) }
}
