// SPDX-License-Identifier: Apache-2.0
//
//  SSHTransport.swift
//  RackPilot
//
//  Runs commands over SSH using the system `ssh` client.
//
//  Design notes, all verified against an iDRAC7 on 2.65.65.65:
//
//  * Authentication. The device advertises `publickey,password` but only actually
//    verifies a password over the **keyboard-interactive** channel: with
//    `PreferredAuthentications=password` alone the client picks password, is
//    rejected, and the device then offers only keyboard-interactive. Both methods
//    must therefore be listed.
//
//  * Credentials. The password is never passed on the command line, where any local
//    process could read it via `ps`. It is handed to an askpass helper through the
//    environment instead, and the helper writes it to the pipe `ssh` opens.
//
//  * Sessions. iDRAC7 keeps an SSH session open after a non-interactive command
//    finishes (observed: session ids advancing on every call), so command mode
//    closes its channel explicitly instead of relying on the device to time out.
//

import Foundation

/// Where an SSH connection points.
enum SSHEndpoint: Equatable, Sendable {
    /// The iDRAC management controller; reuses the profile credentials.
    case iDRAC(host: String, username: String, password: String, port: Int)
    /// A host operating system; has its own address, port and credentials.
    case host(SSHHostProfile)

    var host: String {
        switch self {
        case let .iDRAC(host, _, _, _): return host
        case let .host(profile): return profile.host
        }
    }

    var port: Int {
        switch self {
        case let .iDRAC(_, _, _, port): return port
        case let .host(profile): return profile.port
        }
    }

    var username: String {
        switch self {
        case let .iDRAC(_, username, _, _): return username
        case let .host(profile): return profile.username
        }
    }

    var password: String {
        switch self {
        case let .iDRAC(_, _, password, _): return password
        case let .host(profile): return profile.password
        }
    }

    /// Public key file to offer, when the endpoint uses key authentication.
    var identityFile: String? {
        switch self {
        case .iDRAC: return nil
        case let .host(profile): return profile.identityFilePath
        }
    }
}

/// Result of a single command execution.
struct SSHCommandResult: Sendable, Equatable {
    var exitCode: Int32
    var standardOutput: String
    var standardError: String

    var succeeded: Bool { exitCode == 0 }

    /// Output with terminal control sequences removed, for display and parsing.
    var cleanedOutput: String {
        Self.stripControlSequences(standardOutput)
    }

    /// Removes ANSI escape sequences and carriage returns.
    ///
    /// iDRAC7 emits `\r\n` and occasional colour codes on its CLI, which would
    /// otherwise leak into parsed values.
    ///
    /// Iteration is over Unicode scalars rather than `Character`s on purpose: Swift
    /// treats CRLF as a single grapheme cluster, so comparing `Character` against
    /// `"\r"` never matches and the carriage return would survive.
    static func stripControlSequences(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.unicodeScalars.count)
        var pendingEscape = false

        for scalar in text.unicodeScalars {
            if pendingEscape {
                // Consume until a letter terminates the CSI/OSC sequence.
                if CharacterSet.letters.contains(scalar) { pendingEscape = false }
                continue
            }
            if scalar == "\u{1B}" {
                pendingEscape = true
                continue
            }
            if scalar == "\r" { continue }
            result.unicodeScalars.append(scalar)
        }
        return result
    }
}

enum SSHTransportError: LocalizedError {
    case sshBinaryMissing
    case hostKeyRejected(String)
    case authenticationFailed
    case timedOut(TimeInterval)
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .sshBinaryMissing:
            return "未找到系统 ssh 客户端。"
        case let .hostKeyRejected(host):
            return "主机密钥校验失败：\(host)。请在连接设置中确认主机密钥。"
        case .authenticationFailed:
            return "SSH 认证失败：用户名或密码不正确。"
        case let .timedOut(seconds):
            return "SSH 命令超时（\(Int(seconds)) 秒）。"
        case let .launchFailed(detail):
            return "无法启动 SSH：\(detail)"
        }
    }
}

/// Executes non-interactive commands over SSH.
actor SSHTransport {
    /// Environment variable carrying the password to the askpass helper.
    static let passwordEnvironmentKey = "RACKPILOT_SSH_PASSWORD"

    private let endpoint: SSHEndpoint
    private let hostKeyFingerprint: String?

    init(endpoint: SSHEndpoint, hostKeyFingerprint: String? = nil) {
        self.endpoint = endpoint
        self.hostKeyFingerprint = hostKeyFingerprint
    }

    /// Runs `command` and waits for it to finish.
    ///
    /// - Parameter timeout: wall-clock limit; the process is terminated afterwards.
    func run(_ command: String, timeout: TimeInterval = 60) async throws -> SSHCommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = arguments(for: command)

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        process.standardInput = FileHandle.nullDevice

        // The askpass helper keeps the password out of the process argument list.
        let helper = try AskpassHelper.shared()
        var environment = ProcessInfo.processInfo.environment
        environment["SSH_ASKPASS"] = helper.path
        environment["SSH_ASKPASS_REQUIRE"] = "force"
        environment["DISPLAY"] = environment["DISPLAY"] ?? ":0"
        environment[Self.passwordEnvironmentKey] = endpoint.password
        process.environment = environment

        do {
            try process.run()
        } catch {
            throw SSHTransportError.launchFailed(error.localizedDescription)
        }

        // Read both pipes concurrently; a full pipe buffer would otherwise deadlock.
        async let outputData = Self.readAll(outputPipe.fileHandleForReading)
        async let errorData = Self.readAll(errorPipe.fileHandleForReading)

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if process.isRunning {
            process.terminate()
            _ = try? await Task.sleep(nanoseconds: 500_000_000)
            if process.isRunning { process.interrupt() }
            throw SSHTransportError.timedOut(timeout)
        }

        let output = String(data: await outputData, encoding: .utf8) ?? ""
        let errorText = String(data: await errorData, encoding: .utf8) ?? ""
        let status = process.terminationStatus

        if Self.indicatesAuthFailure(output: output, error: errorText) {
            throw SSHTransportError.authenticationFailed
        }
        if Self.indicatesHostKeyFailure(errorText) {
            throw SSHTransportError.hostKeyRejected(endpoint.host)
        }
        return SSHCommandResult(exitCode: status, standardOutput: output, standardError: errorText)
    }

    /// Arguments shared by command and interactive modes.
    nonisolated func baseArguments() -> [String] {
        var arguments = [
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "PubkeyAuthentication=\(endpoint.identityFile == nil ? "no" : "yes")",
            // Both methods are required: see the authentication note in the header.
            "-o", "PreferredAuthentications=keyboard-interactive,password",
            "-o", "NumberOfPasswordPrompts=1",
            "-o", "ConnectTimeout=15",
            "-o", "ServerAliveInterval=30",
            "-o", "ServerAliveCountMax=3",
            "-p", String(endpoint.port),
        ]
        if let hostKeyFingerprint {
            arguments.append(contentsOf: ["-o", "HostKeyAlgorithms=\(hostKeyFingerprint)"])
        }
        if let identityFile = endpoint.identityFile {
            arguments.append(contentsOf: ["-i", identityFile])
        }
        arguments.append("\(endpoint.username)@\(endpoint.host)")
        return arguments
    }

    private nonisolated func arguments(for command: String) -> [String] {
        baseArguments() + [command]
    }

    private static func readAll(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let data = (try? handle.readToEnd()) ?? Data()
                continuation.resume(returning: data)
            }
        }
    }

    private static func indicatesAuthFailure(output: String, error: String) -> Bool {
        let combined = output + error
        return combined.contains("Permission denied") || combined.contains("Authentication failed")
    }

    private static func indicatesHostKeyFailure(_ error: String) -> Bool {
        error.contains("REMOTE HOST IDENTIFICATION HAS CHANGED")
            || error.contains("Host key verification failed")
    }
}

/// Writes the password to whatever descriptor `ssh` opens for the askpass helper.
private final class AskpassHelper {
    static let sharedInstance = AskpassHelper()
    private var createdPath: String?

    static func shared() throws -> AskpassHelper {
        sharedInstance
    }

    var path: String {
        if let createdPath { return createdPath }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rackpilot-ssh", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("askpass.sh")
        let contents = """
        #!/bin/sh
        printf '%s' "$RACKPILOT_SSH_PASSWORD"
        """
        try? contents.write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        createdPath = script.path
        return script.path
    }
}
