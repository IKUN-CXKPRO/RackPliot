// SPDX-License-Identifier: Apache-2.0
//
//  SessionManagementService.swift
//  RackPilot
//
//  Lists the sessions currently open on the iDRAC and releases selected ones.
//
//  iDRAC7 caps Redfish sessions at 8 and web sessions separately. When the cap is
//  hit every login fails with `RAC0218`, including RackPilot's own. This service
//  exists so the user can see what is holding slots and free them without resetting
//  the iDRAC.
//
//  Safety: only sessions whose owner can be attributed to this application are
//  offered for bulk release. Sessions belonging to other clients are listed but
//  require an explicit per-session confirmation.
//

import Foundation

/// One open session on the iDRAC.
struct RemoteSession: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case redfish = "Redfish"
        case web = "Web"
    }

    var id: String
    var kind: Kind
    /// `UserName` for Redfish sessions; the account name for web sessions.
    var userName: String
    /// Session id as reported by the device.
    var remoteID: String
    /// `Location` used to delete the session.
    var location: String
    /// True when RackPilot created this session and may therefore close it freely.
    var ownedByApp: Bool
    /// Creation time when the device reports it.
    var created: Date?

    var summary: String {
        var parts = [kind.rawValue, userName.isEmpty ? "未知用户" : userName]
        if let created { parts.append(Format.relative(created)) }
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

    /// Session locations created by this app during the current connection.
    ///
    /// Anything not in this set belongs to another client and must not be closed
    /// automatically.
    private func ownedLocations() async -> Set<String> {
        Set(await service.ownedSessionLocations)
    }

    func refresh() async {
        isLoading = true
        lastError = nil
        defer { isLoading = false }
        do {
            sessions = try await loadSessions()
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func loadSessions() async throws -> [RemoteSession] {
        let owned = await ownedLocations()
        let collection = try await service.redfish.get(iDRACPath.sessions)
        let members = collection["Members"]?.arrayValue ?? []
        var result: [RemoteSession] = []
        for member in members {
            guard let path = member.odataID else { continue }
            guard let detail = try? await service.redfish.get(path) else { continue }
            let location = Self.normalize(path)
            result.append(
                RemoteSession(
                    id: location,
                    kind: .redfish,
                    userName: detail.string(at: "UserName") ?? "",
                    remoteID: detail.string(at: "Id") ?? path.split(separator: "/").last.map(String.init) ?? "",
                    location: location,
                    ownedByApp: owned.contains(location),
                    created: Self.parseDate(detail.string(at: "Created"))
                )
            )
        }
        return result.sorted { $0.remoteID > $1.remoteID }
    }

    /// Releases a single session.
    func release(_ session: RemoteSession) async {
        isLoading = true
        lastError = nil
        defer { isLoading = false }
        do {
            try await service.redfish.delete(session.location)
            lastActionResult = "已释放会话 \(session.remoteID)（\(session.userName)）。"
            await refresh()
        } catch {
            lastError = "释放会话 \(session.remoteID) 失败：\(error.localizedDescription)"
        }
    }

    /// Releases every session this application created.
    ///
    /// Sessions owned by other clients are left untouched.
    func releaseOwned() async {
        let owned = sessions.filter(\.ownedByApp)
        guard !owned.isEmpty else {
            lastActionResult = "没有由 RackPilot 创建的会话。"
            return
        }
        isLoading = true
        lastError = nil
        defer { isLoading = false }

        var released = 0
        var failures: [String] = []
        for session in owned {
            do {
                try await service.redfish.delete(session.location)
                released += 1
            } catch {
                failures.append("\(session.remoteID)：\(error.localizedDescription)")
            }
        }
        lastActionResult = "已释放 \(released)/\(owned.count) 个 RackPilot 会话。"
        if !failures.isEmpty {
            lastError = "部分会话释放失败：" + failures.joined(separator: "；")
        }
        await refresh()
    }

    // MARK: - Helpers

    private static func normalize(_ path: String) -> String {
        if path.hasPrefix("http"), let url = URL(string: path) { return url.path }
        return path.hasPrefix("/") ? path : "/" + path
    }

    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: raw) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: raw)
    }
}
