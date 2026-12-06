// SPDX-License-Identifier: Apache-2.0
//
//  ConnectionProfile.swift
//  RackPilot
//
//  Connection parameters are user data, never hard-coded. Passwords live in the
//  Keychain; everything else is stored as JSON in user defaults.
//

import Foundation

struct ConnectionProfile: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var host: String
    var port: Int
    /// SSH port for RACADM and IPMI-adjacent operations.
    ///
    /// Kept separate from the HTTPS port because a forwarded setup maps them to
    /// different public ports (for example 443→23145 and 22→22145), and using the HTTPS
    /// port for SSH would fail.
    var sshPort: Int = 22
    /// Port carrying the HTML5 console video WebSocket.
    ///
    /// The device reports its own value (10203), but a forwarded setup may publish a
    /// different public port, so the reachable port is configured here instead.
    var consolePort: Int = 10203
    /// IPMI (RMCP+) port, UDP on the device side.
    var ipmiPort: Int = 623
    var username: String
    var rememberPassword: Bool
    /// Use Redfish session auth (X-Auth-Token). Basic auth remains available as fallback.
    var preferSessionAuth: Bool
    var allowInsecureTLS: Bool
    var lastConnected: Date?

    init(
        id: UUID = UUID(),
        name: String = "",
        host: String = "",
        port: Int = 443,
        username: String = "root",
        rememberPassword: Bool = true,
        preferSessionAuth: Bool = true,
        allowInsecureTLS: Bool = false,
        lastConnected: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.rememberPassword = rememberPassword
        self.preferSessionAuth = preferSessionAuth
        self.allowInsecureTLS = allowInsecureTLS
        self.lastConnected = lastConnected
    }

    var displayName: String {
        name.isEmpty ? host : name
    }

    var baseURL: URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = port
        return components.url
    }

    var keychainAccount: String { "idrac-\(id.uuidString)" }
}

enum ConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case awaitingCertificateApproval(CertificateFingerprint)
    case connected
    case failed(String)

    var isConnected: Bool { self == .connected }
}

/// Persists profiles (user defaults) and passwords (Keychain).
final class ConnectionStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let keychain: KeychainStore
    private let profilesKey = "rackpilot.connectionProfiles"
    private let lastProfileKey = "rackpilot.lastProfileID"

    init(defaults: UserDefaults = .standard, keychain: KeychainStore = KeychainStore()) {
        self.defaults = defaults
        self.keychain = keychain
    }

    func load() -> [ConnectionProfile] {
        guard let data = defaults.data(forKey: profilesKey),
              let profiles = try? JSONDecoder().decode([ConnectionProfile].self, from: data)
        else { return [] }
        return profiles
    }

    func save(_ profiles: [ConnectionProfile]) {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: profilesKey)
        }
    }

    var lastProfileID: UUID? {
        get {
            guard let raw = defaults.string(forKey: lastProfileKey) else { return nil }
            return UUID(uuidString: raw)
        }
        set { defaults.set(newValue?.uuidString, forKey: lastProfileKey) }
    }

    func password(for profile: ConnectionProfile) -> String? {
        try? keychain.get(account: profile.keychainAccount)
    }

    func setPassword(_ password: String?, for profile: ConnectionProfile) throws {
        guard let password, !password.isEmpty else {
            try keychain.remove(account: profile.keychainAccount)
            return
        }
        try keychain.set(password, account: profile.keychainAccount)
    }
}
