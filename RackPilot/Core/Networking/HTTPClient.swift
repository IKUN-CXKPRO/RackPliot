// SPDX-License-Identifier: Apache-2.0
//
//  HTTPClient.swift
//  RackPilot
//
//  URLSession wrapper used by every HTTP-based service (Redfish, WS-Man, legacy
//  web interface). Handles timeouts, self-signed certificate pinning and
//  translation of transport failures into `RackPilotError`.
//

import Foundation
import Security

struct HTTPResponse: Sendable {
    var status: Int
    var headers: [String: String]
    var body: Data

    var text: String { String(data: body, encoding: .utf8) ?? "" }

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

final class HTTPClient: NSObject, URLSessionDelegate, @unchecked Sendable {
    let baseURL: URL
    let host: String
    let timeout: TimeInterval
    private let trustStore: CertificateTrustStore
    private var session: URLSession!
    private let lock = NSLock()
    private var rejected: CertificateFingerprint?

    init(baseURL: URL, timeout: TimeInterval = 30, trustStore: CertificateTrustStore = .shared) {
        self.baseURL = baseURL
        self.host = baseURL.host ?? baseURL.absoluteString
        self.timeout = timeout
        self.trustStore = trustStore
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 4
        configuration.httpShouldSetCookies = true
        configuration.httpCookieAcceptPolicy = .always
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    // MARK: - Requests

    func request(
        path: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        query: [URLQueryItem] = []
    ) async throws -> HTTPResponse {
        guard var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw RackPilotError.invalidURL(path)
        }
        if !query.isEmpty { components.queryItems = (components.queryItems ?? []) + query }
        guard let url = components.url else { throw RackPilotError.invalidURL(path) }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = timeout
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }

        resetRejected()

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            if let fingerprint = takeRejected() {
                throw RackPilotError.certificateRejected(fingerprint)
            }
            throw RackPilotError.from(urlError: error)
        } catch {
            throw RackPilotError.transport(error.localizedDescription)
        }

        if let fingerprint = takeRejected() {
            throw RackPilotError.certificateRejected(fingerprint)
        }
        guard let http = response as? HTTPURLResponse else {
            throw RackPilotError.transport("非 HTTP 响应")
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String { headers[key] = value }
        }
        return HTTPResponse(status: http.statusCode, headers: headers, body: data)
    }

    /// Performs a request purely to learn the server certificate fingerprint.
    func probeCertificate() async -> CertificateFingerprint? {
        _ = try? await request(path: "/redfish/v1/")
        return takeRejected()
    }

    private func resetRejected() {
        lock.lock(); rejected = nil; lock.unlock()
    }

    private func takeRejected() -> CertificateFingerprint? {
        lock.lock(); defer { lock.unlock() }
        let value = rejected
        rejected = nil
        return value
    }

    // MARK: - URLSessionDelegate

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let fingerprint = CertificateInspector.fingerprint(for: trust)
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        if trustStore.isTrusted(fingerprint, for: host) {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }

        // Not pinned yet (or mismatched): refuse and surface the fingerprint so the
        // UI can ask the user to confirm it explicitly.
        lock.lock(); rejected = fingerprint; lock.unlock()
        completionHandler(.cancelAuthenticationChallenge, nil)
    }
}

extension HTTPResponse {
    /// Maps non-2xx responses to typed errors.
    func validated() throws -> HTTPResponse {
        switch status {
        case 200 ..< 300:
            return self
        case 401:
            throw RackPilotError.unauthorized
        case 403:
            throw RackPilotError.forbidden
        case 404:
            throw RackPilotError.notFound(text.isEmpty ? "(未知路径)" : text.prefix(200).description)
        default:
            throw RackPilotError.httpStatus(status, body: text)
        }
    }
}
