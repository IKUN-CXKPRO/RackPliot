// SPDX-License-Identifier: Apache-2.0
//
//  PTYProcess.swift
//  RackPilot
//
//  Runs a child process attached to a pseudo-terminal and drives its prompts.
//
//  Why a PTY instead of pipes + an askpass script: inside the App Sandbox, `ssh`
//  would not execute the askpass helper written to the container's temporary
//  directory, so no password was ever delivered and the device answered
//  "Permission denied" - which the previous implementation reported as a wrong
//  username or password. A PTY needs no helper binary: the password is written to the
//  master side of the terminal when the prompt appears.
//
//  The same class backs the interactive SSH terminal, where output is forwarded to
//  the emulator instead of being parsed.
//

import Darwin
import Foundation

/// A child process connected to a pseudo-terminal.
final class PTYProcess {
    private(set) var pid: pid_t = 0
    private(set) var master: Int32 = -1
    private var didClose = false
    /// Exit status captured by `isRunning`, so `waitUntilExit` can still report it.
    private var cachedExitStatus: Int32?
    private var hasReaped = false

    deinit {
        close()
    }

    /// Starts the process.
    ///
    /// - Parameter windowSize: initial terminal size; the SSH server uses it to lay
    ///   out output, so a sensible default avoids wrapped or truncated text.
    func spawn(
        executable: String,
        arguments: [String],
        environment: [String: String],
        windowSize: (columns: UInt16, rows: UInt16) = (200, 50)
    ) throws {
        // The C shim owns pty creation and the fork/exec pair, because Swift cannot
        // call fork() and posix_spawn cannot establish a controlling terminal.
        var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) }
        argv.append(nil)
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        let executableCString = strdup(executable)
        defer {
            for case let pointer? in argv { free(pointer) }
            for case let pointer? in envp { free(pointer) }
            free(executableCString)
        }

        var childMaster: Int32 = -1
        let childPID: pid_t = argv.withUnsafeMutableBufferPointer { argvBuffer in
            envp.withUnsafeMutableBufferPointer { envpBuffer in
                rackpilot_spawn_pty(
                    executableCString,
                    argvBuffer.baseAddress,
                    envpBuffer.baseAddress,
                    &childMaster,
                    Int32(windowSize.columns),
                    Int32(windowSize.rows)
                )
            }
        }

        guard childPID > 0, childMaster >= 0 else {
            let code = errno
            if childMaster >= 0 { Darwin.close(childMaster) }
            throw PTYError.spawnFailed(code)
        }

        pid = childPID
        master = childMaster
        // Non-blocking so reads can be bounded by a deadline.
        let flags = fcntl(childMaster, F_GETFL)
        _ = fcntl(childMaster, F_SETFL, flags | O_NONBLOCK)
    }

    /// Updates the terminal size and notifies the child.
    func resize(columns: UInt16, rows: UInt16) {
        guard master >= 0 else { return }
        _ = rackpilot_resize_pty(master, Int32(columns), Int32(rows))
    }

    /// Reads whatever output is currently available.
    func readAvailable() -> Data {
        guard master >= 0 else { return Data() }
        var buffer = [UInt8](repeating: 0, count: 8192)
        var collected = Data()
        while true {
            let count = read(master, &buffer, buffer.count)
            if count > 0 {
                collected.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                break
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                break
            } else {
                break
            }
        }
        return collected
    }

    /// Writes to the terminal.
    @discardableResult
    func write(_ data: Data) -> Int {
        guard master >= 0 else { return -1 }
        return data.withUnsafeBytes { pointer -> Int in
            guard let base = pointer.baseAddress else { return -1 }
            return Darwin.write(master, base, data.count)
        }
    }

    func write(_ text: String) {
        _ = write(Data(text.utf8))
    }

    /// Whether the child has exited.
    ///
    /// A zombie is still addressable by `kill(pid, 0)`, so liveness alone is not
    /// enough: `waitpid` reaps it, and the status is cached for `waitUntilExit`.
    var isRunning: Bool {
        guard pid > 0, !hasReaped else { return false }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid {
            hasReaped = true
            cachedExitStatus = Self.decode(status)
            return false
        }
        return result == 0
    }

    private static func decode(_ status: Int32) -> Int32 {
        if (status & 0x7F) == 0 { return (status >> 8) & 0xFF }
        return -(status & 0x7F)
    }

    /// Waits for the child to exit, then returns its status code.
    func waitUntilExit(timeout: TimeInterval) -> Int32? {
        if hasReaped { return cachedExitStatus }
        guard pid > 0 else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        var status: Int32 = 0
        while Date() < deadline {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid {
                hasReaped = true
                cachedExitStatus = Self.decode(status)
                return cachedExitStatus
            }
            usleep(20_000)
        }
        return nil
    }

    /// Terminates the child.
    func terminate() {
        guard pid > 0 else { return }
        kill(pid, SIGTERM)
        if !isRunning {
            return
        }
        usleep(200_000)
        kill(pid, SIGKILL)
    }

    func close() {
        guard !didClose else { return }
        didClose = true
        if master >= 0 {
            Darwin.close(master)
            master = -1
        }
    }
}

enum PTYError: LocalizedError {
    case openFailed(Int32)
    case spawnFailed(Int32)

    var errorDescription: String? {
        switch self {
        case let .openFailed(code):
            return "无法创建伪终端（errno \(code)）。"
        case let .spawnFailed(code):
            return "无法启动进程（errno \(code)）。"
        }
    }
}
