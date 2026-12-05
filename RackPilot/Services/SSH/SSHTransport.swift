// SPDX-License-Identifier: Apache-2.0
//
//  SSHTransport.swift
//  RackPilot
//
//  Runs commands over SSH through a pseudo-terminal multiplexed by a control master.
//
//  Three problems this design fixes, all observed on a real iDRAC7 2.65.65.65:
//
//  1. Authentication. The device advertises `publickey,password` but only verifies a
//     password over the keyboard-interactive channel, so both methods must be offered.
//     The password is written to the PTY when the prompt appears; an askpass helper
//     does not work inside the App Sandbox, where `ssh` will not execute a script from
//     the container's temporary directory and silently fails with "Permission denied"
//     - which the first implementation reported as a wrong password.
//
//  2. Session exhaustion. Every plain `ssh` invocation leaves a session open on the
//     device, and iDRAC7 allows only a few. Four commands were enough to trigger
//     "No more sessions are available for this type of connection", which also blocks
//     logging in. A single persistent control master keeps exactly one session open
//     and every command rides on it.
//
//  3. Latency. Establishing a session costs ~2.6 s. Reusing the master removes that
//     from every call; what remains is the ~4 s RACADM itself needs on this firmware.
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

    /// Unique identifier used to name the control socket.
    var controlSocketKey: String {
        "\(username)@\(host):\(port)"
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
    /// Iteration is over Unicode scalars rather than `Character`s on purpose: Swift
    /// treats CRLF as a single grapheme cluster, so comparing `Character` against
    /// `"\r"` never matches and the carriage return would survive.
    static func stripControlSequences(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.unicodeScalars.count)
        var pendingEscape = false
        for scalar in text.unicodeScalars {
            if pendingEscape {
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

enum SSHTransportError: LocalizedError, Equatable {
    case hostKeyRejected(String)
    case authenticationFailed
    case timedOut(TimeInterval)
    case launchFailed(String)
    case sessionExhausted

    var errorDescription: String? {
        switch self {
        case let .hostKeyRejected(host):
            return "主机密钥校验失败：\(host)。请在连接设置中确认主机密钥。"
        case .authenticationFailed:
            return "iDRAC 拒绝了 SSH 登录（用户名或密码不正确）。"
        case let .timedOut(seconds):
            return "SSH 命令超时（\(Int(seconds)) 秒）。"
        case let .launchFailed(detail):
            return "无法启动 SSH：\(detail)"
        case .sessionExhausted:
            return "iDRAC 的 SSH 会话数已达上限。请稍后重试，或在「会话管理」中释放会话。"
        }
    }
}

/// Executes commands over a persistent SSH control master.
actor SSHTransport {
    private let endpoint: SSHEndpoint
    private let hostKeyFingerprint: String?

    /// Whether a control master has been established for this endpoint.
    private var isMasterReady = false
    /// Prevents two callers from racing to create the master.
    private var masterTask: Task<Void, Error>?

    /// How long the master stays alive after the last command.
    private static let controlPersistSeconds = 600

    init(endpoint: SSHEndpoint, hostKeyFingerprint: String? = nil) {
        self.endpoint = endpoint
        self.hostKeyFingerprint = hostKeyFingerprint
    }

    // MARK: - Public API

    /// Runs `command` and waits for it to finish.
    func run(_ command: String, timeout: TimeInterval = 60) async throws -> SSHCommandResult {
        try await ensureMaster()

        // Fast path: the master is up, so this spawns no new session.
        let result = try await execute(
            arguments: muxArguments() + [command],
            timeout: timeout,
            expectsPassword: false
        )
        if result.exitCode == 255, Self.indicatesMasterGone(result.standardOutput) {
            // The master timed out under us; rebuild once and retry.
            isMasterReady = false
            try await ensureMaster()
            return try await execute(
                arguments: muxArguments() + [command],
                timeout: timeout,
                expectsPassword: false
            )
        }
        return result
    }

    /// Releases the control master, closing the single SSH session it holds.
    ///
    /// Called on disconnect and on application termination so the device is not left
    /// holding a session for this app.
    func shutdown() async {
        guard isMasterReady else { return }
        isMasterReady = false
        _ = try? await execute(
            arguments: ["-S", Self.controlPath(for: endpoint), "-O", "exit", "\(endpoint.username)@\(endpoint.host)"],
            timeout: 10,
            expectsPassword: false
        )
    }

    // MARK: - Master management

    /// Establishes the shared connection, reusing the in-flight attempt if any.
    private func ensureMaster() async throws {
        if isMasterReady { return }
        if let existing = masterTask {
            try await existing.value
            return
        }
        let task = Task { try await self.startMaster() }
        masterTask = task
        do {
            try await task.value
            isMasterReady = true
            masterTask = nil
        } catch {
            masterTask = nil
            throw error
        }
    }

    private func startMaster() async throws {
        let arguments = baseArguments(muxMode: "yes") + ["true"]
        _ = try await execute(arguments: arguments, timeout: 45, expectsPassword: true)
    }

    /// Arguments for a request that rides on the existing master.
    private func muxArguments() -> [String] {
        ["-S", Self.controlPath(for: endpoint), "-o", "ControlMaster=no"] + hostArguments()
    }

    /// Arguments used to establish the master.
    private func baseArguments(muxMode: String) -> [String] {
        [
            "-M", "-S", Self.controlPath(for: endpoint),
            "-o", "ControlMaster=\(muxMode)",
            "-o", "ControlPersist=\(Self.controlPersistSeconds)",
        ] + hostArguments()
    }

    /// Connection options shared by every invocation.
    private func hostArguments() -> [String] {
        var arguments = [
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "UserKnownHostsFile=/dev/null",
            "-o", "PubkeyAuthentication=\(endpoint.identityFile == nil ? "no" : "yes")",
            // Both methods must be offered: iDRAC7 advertises password but only
            // verifies it over keyboard-interactive.
            "-o", "PreferredAuthentications=keyboard-interactive,password",
            "-o", "NumberOfPasswordPrompts=1",
            "-o", "ConnectTimeout=15",
            "-o", "ServerAliveInterval=30",
            "-o", "ServerAliveCountMax=3",
            "-o", "LogLevel=ERROR",
            "-p", String(endpoint.port),
        ]
        if let identityFile = endpoint.identityFile {
            arguments.append(contentsOf: ["-i", identityFile])
        }
        arguments.append("\(endpoint.username)@\(endpoint.host)")
        return arguments
    }

    private static func controlSocketDirectory() -> URL {
        // The container temporary directory is writable inside the sandbox and its
        // path is short, which matters because sun_path is limited to 104 bytes.
        FileManager.default.temporaryDirectory
            .appendingPathComponent("rackpilot-ssh", isDirectory: true)
    }

    private static func controlPath(for endpoint: SSHEndpoint) -> String {
        let directory = controlSocketDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(safeKey(for: endpoint.controlSocketKey)).path
    }

    /// Shortens an arbitrary key to a fixed-length name that fits a socket path.
    private static func safeKey(for value: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "cm-%016llx", hash)
    }

    // MARK: - Execution

    /// Spawns `ssh` on a PTY, answers the password prompt when asked, and collects output.
    private func execute(
        arguments: [String],
        timeout: TimeInterval,
        expectsPassword: Bool
    ) async throws -> SSHCommandResult {
        let process = PTYProcess()
        do {
            try process.spawn(
                executable: "/usr/bin/ssh",
                arguments: arguments,
                environment: sandboxedEnvironment()
            )
        } catch {
            throw SSHTransportError.launchFailed(error.localizedDescription)
        }

        var output = Data()
        var passwordSent = 0
        let deadline = Date().addingTimeInterval(timeout)
        var exited = false

        while Date() < deadline {
            let chunk = process.readAvailable()
            if !chunk.isEmpty {
                output.append(chunk)
                if expectsPassword, passwordSent == 0, Self.containsPasswordPrompt(output) {
                    passwordSent += 1
                    // A PTY in canonical mode submits the line on carriage return.
                    process.write(endpoint.password + "\r")
                }
            }
            if !process.isRunning {
                exited = true
                let tail = process.readAvailable()
                if !tail.isEmpty { output.append(tail) }
                break
            }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }

        if !exited {
            process.terminate()
            process.close()
            throw SSHTransportError.timedOut(timeout)
        }

        let status = process.waitUntilExit(timeout: 5) ?? -1
        process.close()
        let text = String(data: output, encoding: .utf8) ?? ""

        if text.contains("No more sessions are available") {
            throw SSHTransportError.sessionExhausted
        }
        if text.contains("Permission denied") {
            throw SSHTransportError.authenticationFailed
        }
        if text.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") || text.contains("Host key verification failed") {
            throw SSHTransportError.hostKeyRejected(endpoint.host)
        }

        // The PTY merges both streams; callers only need the text.
        return SSHCommandResult(exitCode: status, standardOutput: text, standardError: "")
    }

    /// Environment for the child `ssh`.
    ///
    /// Only the variables ssh itself needs are forwarded. Passing the whole parent
    /// environment would leak unrelated values into the child, and a minimal
    /// environment also keeps HOME inside the app container.
    private func sandboxedEnvironment() -> [String: String] {
        var environment: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LC_ALL": "en_US.UTF-8",
            "TERM": "xterm-256color",
        ]
        if let home = ProcessInfo.processInfo.environment["HOME"] {
            environment["HOME"] = home
        }
        return environment
    }

    private static func containsPasswordPrompt(_ data: Data) -> Bool {
        guard let text = String(data: data.suffix(4096), encoding: .utf8) else { return false }
        let lower = text.lowercased()
        return lower.contains("password:") || lower.contains("password for")
    }

    private static func indicatesMasterGone(_ text: String) -> Bool {
        text.contains("Control socket connect")
            || text.contains("master is not running")
            || text.contains("Broken pipe")
    }
}
