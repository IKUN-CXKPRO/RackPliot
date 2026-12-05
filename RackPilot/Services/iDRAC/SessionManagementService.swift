// SPDX-License-Identifier: Apache-2.0
//
//  SessionManagementService.swift
//  RackPilot
//
//  Lists every session open on the iDRAC and releases selected ones.
//
//  Two independent sources have to be merged, because each only sees part of the
//  truth on iDRAC7:
//    * `GET /redfish/v1/Sessions` lists Redfish API sessions.
//    * `racadm getssninfo` lists SSH and GUI (web) sessions, which Redfish never shows.
//
//  The earlier version read only the Redfish collection, so a user whose slots were
//  consumed by SSH sessions saw an empty or misleading list - which is why the page
//  was unusable exactly when it was needed.
//

import Foundation

/// One open session on the iDRAC.
struct RemoteSession: Identifiable, Hashable, Sendable {
    enum Source: String, Sendable {
        case redfish = "Redfish"
        case ssh = "SSH"
        case web = "Web"
    }

    var id: String
    var source: Source
    var userName: String
    /// Session id as reported by the device.
    var remoteID: String
    /// Endpoint used to close it: a Redfish path or a RACADM session id.
    var location: String
    /// True when RackPilot created this session and may therefore close it freely.
    var ownedByApp: Bool
    /// Creation/login time when the device reports it.
    var created: Date?
    /// Client address, when the device reports it.
    var clientAddress: String

    var canClose: Bool { !location.isEmpty }

    var summary: String {
        var parts = [source.rawValue]
        parts.append(userName.isEmpty ? "未知用户" : userName)
        if !clientAddress.isEmpty { parts.append(clientAddress) }
        return parts.joined(separator: " · ")
    }
}

@MainActor
final class SessionManagementService: ObservableObject {
    @Published private(set) var sessions: [RemoteSession] = []
    @Published private(set) var isLoading = false
    @Published private(set) var lastError: String?
    @Published private(set) var lastActionResult: String?
    /// Raw shape of the last read, shown on the page so a parsing problem is visible.
    @Published private(set) var diagnostic = "尚未读取"

    private var service: iDRACService?

    /// Created empty so the view can own it with `@StateObject`.
    ///
    /// Holding it in `@State` instead would not subscribe to `objectWillChange`, and
    /// the page would keep rendering the empty first snapshot even after a successful
    /// refresh.
    init() {}

    /// Binds the service once the page knows which iDRAC it is showing.
    func attach(_ service: iDRACService) {
        self.service = service
    }

    /// Reads both sources and merges them.
    ///
    /// A failing source does not abort the refresh: SSH sessions are often the ones
    /// holding the slots, so they must still appear when the Redfish call fails.
    func refresh() async {
        isLoading = true
        lastError = nil
        defer { isLoading = false }

        // `racadm getssninfo` is the only complete source: it lists REDFISH, GUI and
        // SSH sessions, while `/redfish/v1/Sessions` omits the SSH and GUI ones that
        // are usually holding the slots.
        guard let service else {
            sessions = []
            diagnostic = "尚未绑定服务"
            return
        }
        do {
            let raw = try await service.racadmExecute("getssninfo")
            let parsed = RACADMClient.parseSessions(raw)
            // The master may have been rebuilt since it was recorded, which would mark
            // our own channel as another client's. Fall back to the newest SSH session.
            var own = await service.ownSSHSessionID
            if own == nil || !parsed.contains(where: { $0.sessionID == own }) {
                let newest = parsed
                    .filter { $0.type.uppercased() == "SSH" }
                    .compactMap { Int($0.sessionID) }
                    .max()
                own = newest.map(String.init)
                if let own { await service.recordOwnSSHSession(own) }
            }
            let ownSSH = own
            sessions = parsed.map { entry in
                let source: RemoteSession.Source
                switch entry.type.uppercased() {
                case "SSH": source = .ssh
                case "REDFISH": source = .redfish
                default: source = .web
                }
                return RemoteSession(
                    id: "racadm-\(entry.sessionID)",
                    source: source,
                    userName: entry.userName,
                    remoteID: entry.sessionID,
                    location: entry.sessionID,
                    ownedByApp: entry.sessionID == ownSSH,
                    created: Self.parseRACADMDate(entry.loginTime),
                    clientAddress: entry.clientAddress
                )
            }
            let lines = raw.split(separator: "\n").count
            diagnostic = "getssninfo 返回 \(raw.count) 字符 / \(lines) 行 → 解析 \(parsed.count) 条"
        } catch {
            sessions = []
            diagnostic = "getssninfo 失败"
            lastError = "读取会话失败（racadm getssninfo）：\(error.localizedDescription)"
        }
    }

    /// Releases a single session.
    func release(_ session: RemoteSession) async {
        isLoading = true
        lastError = nil
        defer { isLoading = false }
        do {
            try await close(session)
            lastActionResult = "已释放会话 \(session.remoteID)（\(session.userName)）。"
            await refresh()
        } catch {
            lastError = "释放会话 \(session.remoteID) 失败：\(error.localizedDescription)"
        }
    }

    /// Releases every session this application created.
    func releaseOwned() async {
        let owned = sessions.filter(\.ownedByApp)
        guard !owned.isEmpty else {
            lastActionResult = "没有由 RackPilot 创建的会话。"
            return
        }
        await releaseAll(owned, label: "RackPilot 会话")
    }

    /// Closes every session except the ones RackPilot owns.
    ///
    /// Confirmed in the UI because it logs other clients out.
    func releaseOthers() async {
        isLoading = true
        lastError = nil
        defer { isLoading = false }
        do {
            guard let service else { return }
            let count = try await service.closeOtherSessions()
            lastActionResult = count > 0
                ? "已关闭 \(count) 个其他会话，RackPilot 的通道保持不变。"
                : "没有需要关闭的其他会话。"
            await refresh()
        } catch {
            lastError = "关闭其他会话失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    private func releaseAll(_ list: [RemoteSession], label: String) async {
        isLoading = true
        lastError = nil
        defer { isLoading = false }

        var released = 0
        var failures: [String] = []
        for session in list {
            do {
                try await close(session)
                released += 1
            } catch {
                failures.append("\(session.remoteID)：\(error.localizedDescription)")
            }
        }
        lastActionResult = "已释放 \(released)/\(list.count) 个\(label)。"
        if !failures.isEmpty {
            lastError = "部分会话释放失败：" + failures.joined(separator: "；")
        }
        await refresh()
    }

    /// Closes a session using whichever channel its identifier belongs to.
    ///
    /// Entries from `getssninfo` carry a numeric SSNID and are closed with
    /// `racadm closessn`; a Redfish path is closed through the API.
    private func close(_ session: RemoteSession) async throws {
        guard let service else {
            throw RackPilotError.notConnected
        }
        if session.location.allSatisfy(\.isNumber) {
            try await service.closeRACADMSession(id: session.location)
        } else {
            try await service.redfish.delete(session.location)
        }
    }

    private static func normalize(_ path: String) -> String {
        if path.hasPrefix("http"), let url = URL(string: path) { return url.path }
        return path.hasPrefix("/") ? path : "/" + path
    }

    /// Parses an ISO 8601 timestamp from a Redfish session.
    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: raw) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: raw)
    }

    /// Parses the `MM/DD/YYYY HH:MM:SS` stamp from `racadm getssninfo`.
    private static func parseRACADMDate(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "MM/dd/yyyy HH:mm:ss"
        return formatter.date(from: raw)
    }
}
