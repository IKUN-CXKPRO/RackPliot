// SPDX-License-Identifier: Apache-2.0
//
//  SSHHostProfile.swift
//  RackPilot
//
//  Connection settings for a *host* operating system SSH connection.
//
//  Host SSH is deliberately separate from iDRAC SSH: the management controller and
//  the installed OS usually have different addresses, ports and accounts, and
//  conflating them would make the common case (iDRAC on a dedicated port, OS on 22)
//  impossible to express.
//

import Foundation

/// How a host SSH connection authenticates.
enum SSHAuthenticationMethod: String, Codable, CaseIterable, Identifiable, Sendable {
    case password
    case privateKey
    case agent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .password: return "密码"
        case .privateKey: return "私钥"
        case .agent: return "SSH Agent"
        }
    }
}

/// A saved host SSH connection.
struct SSHHostProfile: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var host: String
    var port: Int = 22
    var username: String
    var authentication: SSHAuthenticationMethod = .password
    /// Path to a private key file; used only for `.privateKey`.
    var identityFilePath: String?
    /// Remember the password in the Keychain.
    var rememberPassword: Bool = true
    /// Expected host key fingerprint; empty means trust on first use.
    var hostKeyFingerprint: String = ""
    var lastConnected: Date?

    /// Password for this profile.
    ///
    /// Stored in the Keychain, never in the profile itself.
    var password: String {
        get { SSHHostCredentialStore.password(for: id) ?? "" }
        set { SSHHostCredentialStore.setPassword(newValue, for: id) }
    }

    var displayName: String { name.isEmpty ? host : name }
}

/// Keychain-backed password storage for host SSH profiles.
enum SSHHostCredentialStore {
    private static let service = "com.rackpilot.ssh-host"

    static func password(for id: UUID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    static func setPassword(_ password: String, for id: UUID) {
        let account = id.uuidString
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        guard !password.isEmpty else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let attributes: [String: Any] = [kSecValueData as String: Data(password.utf8)]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = Data(password.utf8)
            SecItemAdd(insert as CFDictionary, nil)
        }
    }
}

/// Persists host SSH profiles.
@MainActor
final class SSHHostProfileStore: ObservableObject {
    @Published private(set) var profiles: [SSHHostProfile] = []

    private let fileURL: URL

    init() {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RackPilot", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("ssh-hosts.json")
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([SSHHostProfile].self, from: data) else {
            profiles = []
            return
        }
        profiles = decoded
    }

    func save() {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    func upsert(_ profile: SSHHostProfile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        save()
    }

    func delete(_ profile: SSHHostProfile) {
        profiles.removeAll { $0.id == profile.id }
        SSHHostCredentialStore.setPassword("", for: profile.id)
        save()
    }
}
