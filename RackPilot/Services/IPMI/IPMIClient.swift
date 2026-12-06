// SPDX-License-Identifier: Apache-2.0
//
//  IPMIClient.swift
//  RackPilot
//
//  IPMI 2.0 (RMCP+) access through the `ipmitool` binary.
//
//  Why a subprocess instead of a pure Swift implementation: IPMI 2.0 requires the
//  RMCP+ session handshake with RAKP authentication and AES-CBC encryption. ipmitool
//  is BSD-3-Clause licensed, which is compatible with Apache-2.0 distribution, and
//  reimplementing the protocol would add risk without adding user value.
//
//  Credential handling: the password is passed through the `IPMI_PASSWORD`
//  environment variable (`-E`), never as a command line argument, so it cannot be
//  read by other local processes through `ps`.
//

import Foundation

/// One sensor reading from the IPMI SDR repository.
struct IPMISensor: Identifiable, Hashable, Sendable {
    var id: String { name }
    var name: String
    /// Raw sensor id in hex, e.g. `30h`.
    var sensorID: String
    /// `ok`, `ns` (no sensor), `nc` (non-critical), `cr` (critical) …
    var status: String
    /// Entity id, e.g. `7.1`.
    var entityID: String
    /// Raw reading text, e.g. `7080 RPM` or `26 degrees C`.
    var reading: String

    var isAvailable: Bool { status == "ok" && !reading.contains("No Reading") }

    /// Numeric part of the reading.
    var value: Double? {
        guard isAvailable else { return nil }
        let digits = reading.split(separator: " ").first.map(String.init) ?? ""
        return Double(digits)
    }

    /// Unit extracted from the reading text.
    var unit: String {
        let parts = reading.split(separator: " ").map(String.init)
        guard parts.count > 1 else { return "" }
        return parts.dropFirst().joined(separator: " ")
    }
}

/// Fan control state of a Dell PowerEdge 11G/12G system.
enum FanControlMode: String, Sendable {
    /// Dell factory automatic thermal control.
    case automatic
    /// Manual override; speed is set by the user.
    case manual
    case unknown
}

/// A fan speed as a percentage.
struct FanSpeed: Sendable, Equatable {
    var percent: Int

    /// Clamps to the range the Dell OEM command accepts.
    var clamped: Int { min(max(percent, 0), 100) }

    /// Hex byte used by the OEM raw command.
    var hexByte: String { String(format: "%02x", clamped) }
}

enum IPMIError: LocalizedError {
    case toolMissing
    case commandFailed(String)
    case timedOut(TimeInterval)
    case sensorUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .toolMissing:
            return """
            未找到 ipmitool。RackPilot 需要它进行 IPMI 通信（风扇控制、底层传感器）。\
            请安装后重试：brew install ipmitool
            """
        case let .commandFailed(detail):
            return "IPMI 命令失败：\(detail)"
        case let .timedOut(seconds):
            return "IPMI 命令超时（\(Int(seconds)) 秒）。"
        case let .sensorUnavailable(name):
            return "传感器 \(name) 当前不可用（主机可能已关机）。"
        }
    }
}

/// Talks to the iDRAC BMC over IPMI 2.0.
actor IPMIClient {
    /// Where a user-chosen ipmitool path is remembered.
    static let customPathDefaultsKey = "RackPilot.ipmitoolPath"

    /// Candidate locations, most specific first.
    ///
    /// Only the bundled copy lives inside the sandbox container; the Homebrew paths
    /// need the absolute-path entitlement in RackPilot.entitlements, and `which` is the
    /// last resort because it also covers a custom PATH.
    private static var candidatePaths: [String] {
        var paths: [String] = []
        if let bundled = Bundle.main.url(forAuxiliaryExecutable: "ipmitool")?.path {
            paths.append(bundled)
        }
        if let custom = UserDefaults.standard.string(forKey: customPathDefaultsKey), !custom.isEmpty {
            paths.append(custom)
        }
        paths.append(contentsOf: [
            "/opt/homebrew/bin/ipmitool",
            "/opt/homebrew/sbin/ipmitool",
            "/usr/local/bin/ipmitool",
            "/usr/local/sbin/ipmitool",
            "/usr/bin/ipmitool",
        ])
        return paths
    }

    private let host: String
    private let username: String
    private let password: String
    private let toolPath: String?
    /// RMCP+ port; 623 unless a forward publishes another.
    private let port: Int

    init(host: String, username: String, password: String, port: Int = 623) {
        self.host = host
        self.username = username
        self.password = password
        self.port = port
        self.toolPath = Self.resolveToolPath()
    }

    static func resolveToolPath() -> String? {
        for path in candidatePaths where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        // Fall back to asking the shell, which also finds a non-standard install.
        if let viaWhich = locateWithWhich(), FileManager.default.isExecutableFile(atPath: viaWhich) {
            return viaWhich
        }
        return nil
    }

    /// Resolves `ipmitool` through `/usr/bin/which`.
    ///
    /// Inside the sandbox a plain `stat` can be refused for paths outside the
    /// container, while the child process may still be allowed to read them, so this
    /// cross-check avoids reporting "not installed" for a working installation.
    private static func locateWithWhich() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        process.arguments = ["ipmitool"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        // A GUI app does not inherit the login shell PATH.
        environment["PATH"] = [
            environment["PATH"] ?? "",
            "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/local/sbin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ].joined(separator: ":")
        process.environment = environment
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return path?.isEmpty == false ? path : nil
    }

    /// Remembers a user-selected ipmitool location.
    static func setCustomPath(_ path: String?) {
        if let path, !path.isEmpty {
            UserDefaults.standard.set(path, forKey: customPathDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: customPathDefaultsKey)
        }
    }

    var isAvailable: Bool { toolPath != nil }

    // MARK: - Raw execution

    /// Runs ipmitool with the given arguments.
    ///
    /// The password is injected via the environment; callers must never place it in
    /// `arguments`.
    func run(_ arguments: [String], timeout: TimeInterval = 30) async throws -> String {
        guard let toolPath else { throw IPMIError.toolMissing }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: toolPath)
        process.arguments = [
            "-I", "lanplus", "-H", host, "-p", String(port), "-U", username, "-E",
        ] + arguments

        var environment = ProcessInfo.processInfo.environment
        environment["IPMI_PASSWORD"] = password
        process.environment = environment

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw IPMIError.commandFailed(error.localizedDescription)
        }

        async let outputData = Self.readAll(outputPipe.fileHandleForReading)
        async let errorData = Self.readAll(errorPipe.fileHandleForReading)

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if process.isRunning {
            process.terminate()
            throw IPMIError.timedOut(timeout)
        }

        let output = String(data: await outputData, encoding: .utf8) ?? ""
        let errorText = String(data: await errorData, encoding: .utf8) ?? ""
        let combined = output + errorText

        // RMCP+ session establishment is flaky on iDRAC7; surface it distinctly so
        // callers can retry instead of reporting a bogus sensor failure.
        if combined.contains("Unable to establish IPMI v2") || combined.contains("no response from RAKP") {
            throw IPMIError.commandFailed("无法建立 IPMI 会话（设备繁忙或网络抖动），请重试。")
        }
        guard process.terminationStatus == 0 else {
            throw IPMIError.commandFailed(combined.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return output
    }

    private static func readAll(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: (try? handle.readToEnd()) ?? Data())
            }
        }
    }

    // MARK: - Sensors

    /// All sensors from the SDR repository.
    func sensors() async throws -> [IPMISensor] {
        Self.parseSensors(try await run(["sdr", "elist"]))
    }

    /// Sensors of one type, e.g. `Fan`, `Temperature`, `Voltage`.
    func sensors(type: String) async throws -> [IPMISensor] {
        Self.parseSensors(try await run(["sdr", "type", type]))
    }

    func fans() async throws -> [IPMISensor] {
        try await sensors(type: "Fan").filter { $0.name.hasPrefix("Fan") && !$0.name.contains("Redundancy") }
    }

    func temperatures() async throws -> [IPMISensor] {
        try await sensors(type: "Temperature")
    }

    /// Parses `ipmitool sdr elist` output.
    ///
    /// Format: `Name | ID | status | entity | reading`, fields separated by ` | `.
    static func parseSensors(_ output: String) -> [IPMISensor] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.components(separatedBy: "|").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard fields.count >= 5 else { return nil }
            let name = fields[0]
            guard !name.isEmpty else { return nil }
            return IPMISensor(
                name: name,
                sensorID: fields[1],
                status: fields[2],
                entityID: fields[3],
                reading: fields[4...].joined(separator: " | ")
            )
        }
    }

    // MARK: - Dell OEM fan control

    /// Checks whether this platform uses the 11G (`0x30 0x30`) or 12G (`0x30 0xce`)
    /// OEM fan commands.
    ///
    /// The R720xd reports `Board Product: PowerEdge R720`, which is 11G.
    static func fanCommandSet(forProduct product: String) -> FanCommandSet {
        let upper = product.uppercased()
        // 12G and later use 0x30 0xce; R720/R720xd/R620 and earlier use 0x30 0x30.
        let twelveGeneration = ["R730", "R630", "R930", "R430", "R530", "R630", "T630", "M630", "C6320"]
        return twelveGeneration.contains { upper.contains($0) } ? .twelfthGeneration : .eleventhGeneration
    }

    enum FanCommandSet: Sendable {
        case eleventhGeneration
        case twelfthGeneration

        var disableAutomatic: [String] {
            switch self {
            case .eleventhGeneration: return ["0x30", "0x30", "0x01", "0x00"]
            case .twelfthGeneration: return ["0x30", "0xce", "0x01", "0x00"]
            }
        }

        var enableAutomatic: [String] {
            switch self {
            case .eleventhGeneration: return ["0x30", "0x30", "0x01", "0x01"]
            case .twelfthGeneration: return ["0x30", "0xce", "0x01", "0x01"]
            }
        }

        func setSpeed(_ speed: FanSpeed) -> [String] {
            switch self {
            case .eleventhGeneration:
                return ["0x30", "0x30", "0x02", "0xff", "0x\(speed.hexByte)"]
            case .twelfthGeneration:
                return ["0x30", "0xce", "0x02", "0xff", "0x\(speed.hexByte)"]
            }
        }
    }

    /// Restores Dell factory automatic fan control.
    ///
    /// This is the safe default and the only state RackPilot leaves the system in
    /// when it quits normally.
    func restoreAutomaticFanControl(commandSet: FanCommandSet) async throws {
        _ = try await run(["raw"] + commandSet.enableAutomatic)
    }

    /// Takes over fan control.
    ///
    /// Must be followed by `setFanSpeed`; the system keeps its previous automatic
    /// policy until a speed is written.
    func disableAutomaticFanControl(commandSet: FanCommandSet) async throws {
        _ = try await run(["raw"] + commandSet.disableAutomatic)
    }

    /// Sets all fans to a percentage.
    func setFanSpeed(_ speed: FanSpeed, commandSet: FanCommandSet) async throws {
        _ = try await run(["raw"] + commandSet.setSpeed(speed))
    }

    // MARK: - Power (IPMI chassis control)

    func chassisPowerStatus() async throws -> String {
        try await run(["chassis", "power", "status"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
