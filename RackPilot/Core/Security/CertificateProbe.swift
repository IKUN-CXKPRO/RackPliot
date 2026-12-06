// SPDX-License-Identifier: Apache-2.0
//
//  CertificateProbe.swift
//  RackPilot
//
//  Reads the certificate a server presents without trusting it.
//
//  Why this exists: the connection path reports a rejected certificate through a shared
//  slot on `HTTPClient`, and concurrent requests reset that slot, so the fingerprint is
//  sometimes lost and the UI can only say "TLS error" with no way for the user to
//  approve the certificate. This probe asks the server directly and is immune to that
//  race.
//

import Foundation

enum CertificateProbe {
    /// Fetches the leaf certificate fingerprint presented on `host:port`.
    ///
    /// The connection is deliberately allowed to complete the TLS handshake against any
    /// certificate, because the point is to show it to the user, not to trust it.
    static func fingerprint(host: String, port: Int, timeout: TimeInterval = 12) async throws -> CertificateFingerprint {
        let collector = FingerprintCollector()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: collector, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = port
        guard let url = components.url else { throw RackPilotError.invalidURL("\(host):\(port)") }

        // A HEAD request is enough: the handshake happens before any response body.
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = timeout

        do {
            _ = try await session.data(for: request)
        } catch {
            // A cancelled challenge or an HTTP error still leaves the fingerprint behind.
            if let fingerprint = collector.fingerprint { return fingerprint }
            throw RackPilotError.transport(error.localizedDescription)
        }
        if let fingerprint = collector.fingerprint { return fingerprint }
        throw RackPilotError.transport("未能读取服务器证书。")
    }
}

/// Accepts any server trust and remembers the certificate it saw.
private final class FingerprintCollector: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: CertificateFingerprint?

    var fingerprint: CertificateFingerprint? {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let fingerprint = CertificateInspector.fingerprint(for: trust) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        lock.lock(); stored = fingerprint; lock.unlock()
        // Accept so the request completes; nothing is persisted here.
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
