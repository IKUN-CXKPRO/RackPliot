// SPDX-License-Identifier: Apache-2.0
//
//  AppEnvironment.swift
//  RackPilot
//
//  Application-wide state: saved connections, the active iDRAC service and the
//  certificate approval flow. Views observe this object; they never create
//  services or touch the Keychain themselves.
//

import Foundation
import SwiftUI

@MainActor
final class AppEnvironment: ObservableObject {
    @Published var profiles: [ConnectionProfile] = []
    @Published var selectedProfileID: UUID?
    @Published var state: ConnectionState = .disconnected
    @Published var service: iDRACService?
    @Published var lastError: String?
    @Published var connectedAt: Date?
    @Published var serverSummary: ServerSummary?
    /// In-memory only; never persisted or logged. Used for the console web login.
    @Published var sessionPassword: String?
    /// One-line summary of the reserved channels, shown after connecting.
    @Published var channelStatus: String?

    private let store: ConnectionStore
    private let trustStore: CertificateTrustStore

    init(store: ConnectionStore = ConnectionStore(), trustStore: CertificateTrustStore = .shared) {
        self.store = store
        self.trustStore = trustStore
        self.profiles = store.load()
        if let last = store.lastProfileID, profiles.contains(where: { $0.id == last }) {
            selectedProfileID = last
        } else {
            selectedProfileID = profiles.first?.id
        }
    }

    var selectedProfile: ConnectionProfile? {
        profiles.first { $0.id == selectedProfileID }
    }

    var isConnected: Bool { state.isConnected && service != nil }

    // MARK: - Profile management

    func upsert(_ profile: ConnectionProfile, password: String?) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        store.save(profiles)
        if let password, profile.rememberPassword {
            try? store.setPassword(password, for: profile)
        } else if !profile.rememberPassword {
            try? store.setPassword(nil, for: profile)
        }
        selectedProfileID = profile.id
    }

    func delete(_ profile: ConnectionProfile) {
        profiles.removeAll { $0.id == profile.id }
        store.save(profiles)
        try? store.setPassword(nil, for: profile)
        trustStore.revoke(host: profile.host)
        if selectedProfileID == profile.id { selectedProfileID = profiles.first?.id }
    }

    func storedPassword(for profile: ConnectionProfile) -> String? {
        store.password(for: profile)
    }

    // MARK: - Connection

    func connect(profile: ConnectionProfile, password: String) async {
        state = .connecting
        lastError = nil
        let service = iDRACService(profile: profile, password: password, sshPort: profile.sshPort)
        do {
            try await service.connect()
            self.service = service
            self.sessionPassword = password
            state = .connected
            connectedAt = Date()
            var updated = profile
            updated.lastConnected = Date()
            upsert(updated, password: profile.rememberPassword ? password : nil)
            store.lastProfileID = profile.id
            serverSummary = await ServerSummary.load(from: service)
            // Reserve the channels the app needs while slots are still free.
            channelStatus = await service.reserveChannels()
        } catch let error as RackPilotError {
            if case let .certificateRejected(fingerprint) = error, let fingerprint {
                state = .awaitingCertificateApproval(fingerprint)
            } else {
                state = .failed(error.localizedDescription)
                lastError = error.localizedDescription
            }
        } catch {
            state = .failed(error.localizedDescription)
            lastError = error.localizedDescription
        }
    }

    func disconnect() async {
        if let service { await service.disconnect() }
        service = nil
        sessionPassword = nil
        channelStatus = nil
        state = .disconnected
        connectedAt = nil
        serverSummary = nil
    }

    /// Called by the certificate sheet after the user confirms the fingerprint.
    func trustCertificate(_ fingerprint: CertificateFingerprint, host: String) {
        trustStore.trust(fingerprint, for: host)
        if case .awaitingCertificateApproval = state { state = .disconnected }
    }

    func cancelCertificateApproval() {
        if case .awaitingCertificateApproval = state { state = .disconnected }
    }

    /// Re-reads the summary shown in the sidebar/header.
    func refreshSummary() async {
        guard let service else { return }
        serverSummary = await ServerSummary.load(from: service)
    }
}

/// Small header summary shown in the sidebar and toolbar.
struct ServerSummary: Sendable, Equatable {
    var model: String
    var serviceTag: String
    var hostName: String
    var powerState: String
    var health: HealthState
    var iDRACVersion: String
    var biosVersion: String
    var redfishVersion: String

    static func load(from service: iDRACService) async -> ServerSummary? {
        async let systemTask = try? await service.system()
        async let managerTask = try? await service.manager()
        async let rootTask = try? await service.resource(iDRACPath.root)
        let (system, manager, root) = await (systemTask, managerTask, rootTask)
        guard let system else { return nil }
        return ServerSummary(
            model: system.json.string(at: "Model") ?? "未知",
            serviceTag: system.json.string(at: "SKU") ?? "-",
            hostName: system.json.string(at: "HostName") ?? "-",
            powerState: system.json.string(at: "PowerState") ?? "-",
            health: system.healthRollup,
            iDRACVersion: manager?.json.string(at: "FirmwareVersion") ?? "-",
            biosVersion: system.json.string(at: "BiosVersion") ?? "-",
            redfishVersion: root?.json.string(at: "RedfishVersion") ?? "-"
        )
    }
}
