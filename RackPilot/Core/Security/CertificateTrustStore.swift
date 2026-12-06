// SPDX-License-Identifier: Apache-2.0
//
//  CertificateTrustStore.swift
//  RackPilot
//
//  iDRAC7 ships a self-signed certificate. Instead of disabling TLS validation
//  globally, RackPilot records the SHA-256 fingerprint of the leaf certificate
//  the user explicitly trusted for a given host, and pins subsequent connections
//  to it. Fingerprints contain no secrets and are stored in user defaults.
//

import Foundation
import CryptoKit
import Security

struct CertificateFingerprint: Hashable, Sendable, Codable {
    var sha256: String
    var subjectSummary: String
    var issuerSummary: String
    var notBefore: Date?
    var notAfter: Date?

    var shortDescription: String {
        let groups = stride(from: 0, to: min(sha256.count, 32), by: 2).map { index -> String in
            let start = sha256.index(sha256.startIndex, offsetBy: index)
            let end = sha256.index(start, offsetBy: 2)
            return String(sha256[start..<end])
        }
        return groups.joined(separator: ":").uppercased()
    }

    var isExpired: Bool {
        guard let notAfter else { return false }
        return notAfter < Date()
    }
}

enum CertificateInspector {
    /// Extracts the leaf certificate from a server trust and builds a fingerprint.
    static func fingerprint(for trust: SecTrust) -> CertificateFingerprint? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return nil }
        let data = SecCertificateCopyData(leaf) as Data
        let digest = SHA256.hash(data: data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        var commonName: CFString?
        SecCertificateCopyCommonName(leaf, &commonName)
        let subject = (commonName as String?) ?? "(无主题)"
        let issuer = (SecCertificateCopyNormalizedIssuerSequence(leaf) as Data?)
            .map { Data($0).base64EncodedString() } ?? ""
        var notBefore: Date?
        var notAfter: Date?
        if let values = SecCertificateCopyNormalizedSubjectSequence(leaf) as Data? {
            _ = values
        }
        let keys = [kSecOIDX509V1ValidityNotBefore, kSecOIDX509V1ValidityNotAfter] as [CFString]
        if let dict = SecCertificateCopyValues(leaf, keys as CFArray, nil) as? [CFString: Any] {
            notBefore = (dict[kSecOIDX509V1ValidityNotBefore] as? [CFString: Any])?[kSecPropertyKeyValue] as? Date
            notAfter = (dict[kSecOIDX509V1ValidityNotAfter] as? [CFString: Any])?[kSecPropertyKeyValue] as? Date
        }
        return CertificateFingerprint(
            sha256: hex,
            subjectSummary: subject,
            issuerSummary: issuer.isEmpty ? "(未知签发者)" : issuer,
            notBefore: notBefore,
            notAfter: notAfter
        )
    }
}

/// Persists the per-host certificate pins the user approved.
final class CertificateTrustStore: @unchecked Sendable {
    static let shared = CertificateTrustStore()

    private let defaults: UserDefaults
    private let lock = NSLock()
    private let key = "rackpilot.certificatePins"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func all() -> [String: CertificateFingerprint] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: CertificateFingerprint].self, from: data)
        else { return [:] }
        return decoded
    }

    func fingerprint(for host: String) -> CertificateFingerprint? {
        lock.lock(); defer { lock.unlock() }
        return all()[host.lowercased()]
    }

    func trust(_ fingerprint: CertificateFingerprint, for host: String) {
        lock.lock(); defer { lock.unlock() }
        var current = all()
        current[host.lowercased()] = fingerprint
        if let data = try? JSONEncoder().encode(current) {
            defaults.set(data, forKey: key)
        }
    }

    func revoke(host: String) {
        lock.lock(); defer { lock.unlock() }
        var current = all()
        current.removeValue(forKey: host.lowercased())
        if let data = try? JSONEncoder().encode(current) {
            defaults.set(data, forKey: key)
        }
    }

    /// Whether this certificate is already known to the user.
    ///
    /// A pin is per-host, but the same device is often reached through several names:
    /// a LAN address, a DDNS hostname, or a forwarded port. Refusing a certificate just
    /// because it arrived under a different host made "TLS error" show up after the user
    /// mapped ports and switched to a domain, even though the certificate was identical.
    /// A matching SHA-256 means the same certificate, so it is accepted either way.
    func isTrusted(_ fingerprint: CertificateFingerprint, for host: String) -> Bool {
        let pins = all()
        if pins[host.lowercased()]?.sha256 == fingerprint.sha256 { return true }
        return pins.values.contains { $0.sha256 == fingerprint.sha256 }
    }
}
