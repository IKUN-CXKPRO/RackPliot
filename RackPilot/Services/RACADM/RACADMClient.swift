// SPDX-License-Identifier: Apache-2.0
//
//  RACADMClient.swift
//  RackPilot
//
//  RACADM command execution and output parsing over the iDRAC SSH channel.
//
//  RACADM is the only interface on iDRAC7 2.65.65.65 that exposes storage
//  configuration, alert destinations, power policy, vFlash and several other areas
//  the Redfish 1.4 implementation of this firmware does not cover.
//
//  All parsing below is written against output captured from a real R720xd; iDRAC7
//  formats differ from later generations and from the RACADM documentation.
//

import Foundation

/// A parsed `key = value` block of RACADM output.
struct RACADMKeyValue: Sendable, Equatable {
    var key: String
    var value: String
}

/// One sensor row from `racadm getsensorinfo`.
struct RACADMSensor: Identifiable, Sendable, Equatable {
    var id: String { key.isEmpty ? name : key }
    /// Fully qualified key, e.g. `iDRAC.Embedded.1#SystemBoardInletTemp`.
    var key: String
    var name: String
    var type: String
    var status: String
    /// Reading including unit, e.g. `26C`. `NA` when the sensor is unavailable.
    var reading: String
    var lowerCritical: String
    var upperCritical: String
    var lowerNonCritical: String
    var upperNonCritical: String
    /// Whether the threshold can be written (`[Y]` in the output).
    var thresholdsWritable: Bool

    /// Numeric reading in degrees Celsius, or `nil` for `NA`.
    var celsius: Double? {
        guard reading.uppercased() != "NA" else { return nil }
        return Double(reading.replacingOccurrences(of: "C", with: ""))
    }

    var isAvailable: Bool { status.lowercased() != "unknown" && celsius != nil }
}

/// One open session from `racadm getssninfo`.
struct RACADMSession: Identifiable, Sendable, Equatable {
    var id: String { sessionID }
    var sessionID: String
    var type: String
    var userName: String
    var clientAddress: String
    var loginTime: String
}

/// Executes RACADM commands and parses their output.
actor RACADMClient {
    private let transport: SSHTransport

    init(transport: SSHTransport) {
        self.transport = transport
    }

    /// Runs a raw RACADM subcommand.
    ///
    /// The `racadm` prefix is added here so callers cannot accidentally run an
    /// arbitrary shell command through this path.
    func execute(_ subcommand: String, timeout: TimeInterval = 60) async throws -> SSHCommandResult {
        let trimmed = subcommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(";") else {
            throw RackPilotError.unsupported("空的 RACADM 命令")
        }
        return try await transport.run("racadm \(trimmed)", timeout: timeout)
    }

    /// Runs a command and fails when RACADM reports an error.
    func executeChecked(_ subcommand: String, timeout: TimeInterval = 60) async throws -> String {
        let result = try await execute(subcommand, timeout: timeout)
        let combined = result.cleanedOutput + result.standardError
        if let error = Self.extractError(combined) {
            throw RackPilotError.unsupported("RACADM \(subcommand)：\(error)")
        }
        guard result.succeeded else {
            throw RackPilotError.unsupported("RACADM \(subcommand) 失败（退出码 \(result.exitCode)）")
        }
        return result.cleanedOutput
    }

    // MARK: - Parsers

    /// Extracts the `RAC####: message` error line, if present.
    static func extractError(_ output: String) -> String? {
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("RAC"), trimmed.contains(":") else { continue }
            let prefix = trimmed.prefix(while: { $0.isNumber || $0 == "R" || $0 == "A" || $0 == "C" })
            guard prefix.count >= 4, prefix.count <= 8 else { continue }
            return trimmed
        }
        if output.contains("ERROR:") {
            return output.split(separator: "\n").first { $0.contains("ERROR:") }.map(String.init)?
                .trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// Parses `key = value` lines.
    static func parseKeyValues(_ output: String) -> [RACADMKeyValue] {
        output.split(separator: "\n").compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let separator = trimmed.firstIndex(of: "=") else { return nil }
            let key = trimmed[..<separator].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { return nil }
            return RACADMKeyValue(key: key, value: value)
        }
    }

    /// Status words that mark the boundary between the sensor name and its data.
    ///
    /// Sensor names contain spaces ("System Board Inlet Temp"), so the name cannot be
    /// taken as the first whitespace-separated token. The first known status word is
    /// used as the boundary instead.
    private static let statusWords: Set<String> = [
        "Ok", "Unknown", "Present", "Absent", "Failed",
        "Critical", "Warning", "Degraded", "Non-Critical",
    ]

    /// Parses `racadm getsensorinfo` output.
    ///
    /// The format uses aligned columns and a `[Key = ...]` line before each sensor:
    ///
    /// ```
    /// Sensor Type : TEMPERATURE
    /// <Sensor Name>            <Status>    <Reading> <lc> <uc>  <lnc>[R/W]  <unc>[R/W]
    /// [Key = iDRAC.Embedded.1#SystemBoardInletTemp]
    /// System Board Inlet Temp       Ok      26C      -7C  47C      3C [Y]      42C [Y]
    /// ```
    static func parseSensors(_ output: String) -> [RACADMSensor] {
        var sensors: [RACADMSensor] = []
        var currentType = ""
        var currentKey = ""

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("Sensor Type :") {
                currentType = line
                    .replacingOccurrences(of: "Sensor Type :", with: "")
                    .trimmingCharacters(in: .whitespaces)
                // Only the TEMPERATURE section emits `[Key = ...]` lines. Without
                // resetting here every sensor in later sections would inherit the
                // last temperature key, which was observed on real output.
                currentKey = ""
                continue
            }
            if line.hasPrefix("[Key = ") {
                currentKey = line
                    .replacingOccurrences(of: "[Key = ", with: "")
                    .replacingOccurrences(of: "]", with: "")
                    .trimmingCharacters(in: .whitespaces)
                continue
            }
            // Header and separator rows carry no data.
            if line.hasPrefix("<") || line.hasPrefix("-") { continue }

            let columns = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard let statusIndex = columns.firstIndex(where: { statusWords.contains($0) }),
                  statusIndex > 0 else { continue }

            let name = columns[..<statusIndex].joined(separator: " ")
            let status = columns[statusIndex]
            let rest = Array(columns[(statusIndex + 1)...])
            guard !rest.isEmpty else { continue }

            // The first field after the status is the reading (or the type for POWER).
            let reading = rest[0]
            var values: [String] = []
            var writable = false
            for token in rest.dropFirst() {
                if token.hasPrefix("[") {
                    if token.contains("Y") { writable = true }
                    continue
                }
                values.append(token)
            }

            func threshold(_ index: Int) -> String {
                values.count > index ? values[index] : "NA"
            }

            sensors.append(
                RACADMSensor(
                    key: currentKey,
                    name: name,
                    type: currentType,
                    status: status,
                    reading: reading,
                    lowerCritical: threshold(0),
                    upperCritical: threshold(1),
                    lowerNonCritical: threshold(2),
                    upperNonCritical: threshold(3),
                    thresholdsWritable: writable
                )
            )
        }
        return sensors
    }

    /// Parses `racadm getssninfo` output.
    ///
    /// Real output on iDRAC7 2.65.65.65:
    ///
    /// ```
    /// SSNID Type      User                          IP Address Login Date/Time
    /// ---------------------------------------------------------------------------
    /// 95    REDFISH   root                          10.0.0.16 12/06/2026 04:53:58
    /// 101   GUI       root                          10.0.0.16 05:02:56
    /// ```
    ///
    /// Columns are space separated but not aligned, and the date is occasionally
    /// truncated when the console is narrow, so the timestamp is read from the right
    /// rather than by fixed position.
    static func parseSessions(_ output: String) -> [RACADMSession] {
        output.split(separator: "\n").compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("-") else { return nil }
            let columns = trimmed.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard columns.count >= 5, Int(columns[0]) != nil else { return nil }

            // The header row has "SSNID" as first token, which fails the Int check above.
            var tokens = columns
            let sessionID = tokens.removeFirst()
            let type = tokens.isEmpty ? "" : tokens.removeFirst()
            guard !type.isEmpty else { return nil }
            let userName = tokens.isEmpty ? "" : tokens.removeFirst()

            // Timestamp: the trailing "HH:MM:SS" and, when present, the "MM/DD/YYYY"
            // before it. Everything between the user name and the timestamp is the
            // client address.
            var timeTokens: [String] = []
            if let last = tokens.last, last.contains(":") {
                timeTokens.insert(tokens.removeLast(), at: 0)
            }
            if let last = tokens.last, last.contains("/"), last.split(separator: "/").count == 3 {
                timeTokens.insert(tokens.removeLast(), at: 0)
            }
            let loginTime = timeTokens.joined(separator: " ")
            let clientAddress = tokens.joined(separator: " ")

            return RACADMSession(
                sessionID: sessionID,
                type: type.uppercased(),
                userName: userName,
                clientAddress: clientAddress,
                loginTime: loginTime
            )
        }
    }

    // MARK: - Convenience

    func sensors() async throws -> [RACADMSensor] {
        Self.parseSensors(try await executeChecked("getsensorinfo"))
    }

    func sessions() async throws -> [RACADMSession] {
        Self.parseSessions(try await executeChecked("getssninfo"))
    }

    func keyValues(_ group: String) async throws -> [RACADMKeyValue] {
        Self.parseKeyValues(try await executeChecked("getconfig -g \(group)"))
    }
}
