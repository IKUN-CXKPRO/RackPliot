// SPDX-License-Identifier: Apache-2.0
//
//  Formatters.swift
//  RackPilot
//
//  Display formatting helpers. No business logic here.
//

import Foundation

enum Format {
    static func bytes(_ value: Int?) -> String {
        guard let value else { return "—" }
        let units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB"]
        var double = Double(value)
        var index = 0
        while double >= 1024, index < units.count - 1 {
            double /= 1024
            index += 1
        }
        return index == 0 ? "\(value) B" : String(format: "%.2f %@", double, units[index])
    }

    static func gigabytes(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.2f GiB", value)
    }

    static func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.0f%%", value)
    }

    static func temperature(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.0f °C", value)
    }

    static func rpm(_ value: Int?) -> String {
        guard let value else { return "—" }
        return "\(value) RPM"
    }

    static func watts(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.0f W", value)
    }

    static func volts(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.2f V", value)
    }

    static func date(_ value: Date?) -> String {
        guard let value else { return "—" }
        return value.formatted(date: .abbreviated, time: .standard)
    }

    static func rawDate(_ raw: String?) -> String {
        guard let raw else { return "—" }
        if let date = LogEntry.parseDate(raw) { return date.formatted(date: .abbreviated, time: .standard) }
        return raw
    }

    /// Short relative description such as "3 分钟前".
    static func relative(_ value: Date?) -> String {
        guard let value else { return "—" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: value, relativeTo: Date())
    }

    static func duration(seconds: Int?) -> String {
        guard let seconds else { return "—" }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: TimeInterval(seconds)) ?? "\(seconds) s"
    }
}

/// Small helper for values that may be missing on this firmware.
extension Optional where Wrapped == String {
    var orDash: String {
        switch self {
        case let .some(value) where !value.isEmpty: return value
        default: return "—"
        }
    }
}
