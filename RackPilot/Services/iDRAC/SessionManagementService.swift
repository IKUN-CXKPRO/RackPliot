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

    private let service: iDRACService

    init(service: iDRACService) {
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

        var collected: [RemoteSession] = []
        var errors: [String] = []

        do {
            collected.append(contentsOf: try await loadRedfishSessions())
        } catch {
            errors.append("Redfish：\(error.localizedDescription)")
        }
        do {
            collected.append(contentsOf: try await loadRACADMSessions())
        } catch {
            errors.append("RACADM：\(error.localizedDescription)")
        }

        sessions = collected.sorted { lhs, rhs in
            (Int(lhs.remoteID) ?? 0) > (Int(rhs.remoteID) ?? 0)
        }
        if !errors.isEmpty {
            lastError = "部分会话来源读取失败 —— " + errors.joined(separator: "；")
        }
    }

    private func loadRedfishSessions() async throws -> [RemoteSession] {
        let owned = Set(await service.ownedSessionLocations)
        let collection = try await service.redfish.get(iDRACPath.sessions)
        let members = collection["Members"]?.arrayValue ?? []
        var result: [RemoteSession] = []
        for member in members {
            guard let path = member.odataID else { continue }
            let location = Self.normalize(path)
            // The detail read is best-effort: a session can disappear mid-refresh.
            let detail = (try? await service.redfish.get(location)) ?? .object([:])
            result.append(
                RemoteSession(
                    id: "redfish-\(location)",
                    source: .redfish,
                    userName: detail.string(at: "UserName") ?? "",
                    remoteID: detail.string(at: "Id")
                        ?? location.split(separator: "/").last.map(String.init) ?? "",
                    location: location,
                    ownedByApp: owned.contains(location),
                    created: Self.parseDate(detail.string(at: "Created")),
                    clientAddress: ""
                )
            )
        }
        return result
    }

    private func loadRACADMSessions() async throws -> [RemoteSession] {
        let entries = try await service.racadmSessions()
        let ownSSH = await service.ownSSHSessionID
        return entries.map { entry in
            RemoteSession(
                id: "racadm-\(entry.sessionID)",
                source: entry.type.uppercased() == "SSH" ? .ssh : .web,
                userName: entry.userName,
                remoteID: entry.sessionID,
                location: entry.sessionID,
                ownedByApp: entry.sessionID == ownSSH,
                created: Self.parseRACADMDate(entry.loginTime),
                clientAddress: entry.clientAddress
            )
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

    private func close(_ session: RemoteSession) async throws {
        switch session.source {
        case .redfish:
            try await service.redfish.delete(session.location)
        case .ssh, .web:
            try await service.closeRACADMSession(id: session.location)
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
