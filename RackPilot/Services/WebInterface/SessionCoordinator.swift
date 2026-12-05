// SPDX-License-Identifier: Apache-2.0
//
//  SessionCoordinator.swift
//  RackPilot
//
//  Single owner of every session RackPilot creates.
//
//  iDRAC7 caps web sessions at 8 and Redfish sessions separately, and a leaked
//  session blocks logins until the device times it out (`RAC0218`). The first
//  version of this app created a session per request, which is what caused the
//  "maximum number of user sessions has been reached" errors in practice.
//
//  Rules enforced here:
//    * one Redfish session per profile, created lazily and reused;
//    * one web session per profile, created only when the console needs it;
//    * concurrent callers await the same in-flight login instead of racing;
//    * a 401 invalidates the session and re-authenticates at most `maxReauth`
//      times per request;
//    * `releaseAll()` runs on disconnect and on app termination.
 

import Foundation

/// Actor that serialises session creation for one connection profile.
actor SessionCoordinator {
    /// Maximum number of re-authentication attempts for a single logical request.
    static let maxReauth = 2

    private let profile: ConnectionProfile
    private let password: String

    private var redfishSessionID: String?
    private var redfishToken: String?
    private var webSessionCookie: String?

    private var redfishLoginTask: Task<(token: String, location: String), Error>?
    private var webLoginTask: Task<String, Error>?

    init(profile: ConnectionProfile, password: String) {
        self.profile = profile
        self.password = password
    }

    // MARK: - Redfish

    /// Returns a valid Redfish auth token, creating a session only if needed.
    ///
    /// Concurrent callers share one login: the first caller starts the task and the
    /// rest await it, so a burst of requests cannot consume several session slots.
    func redfishToken() async throws -> String {
        if let redfishToken { return redfishToken }
        if let task = redfishLoginTask {
            return try await task.value.token
        }
        let task = Task { try await Self.createRedfishSession(profile: profile, password: password) }
        redfishLoginTask = task
        do {
            let result = try await task.value
            redfishToken = result.token
            redfishSessionID = result.location
            redfishLoginTask = nil
            return result.token
        } catch {
            redfishLoginTask = nil
            throw error
        }
    }

    /// Drops the cached Redfish token so the next call re-authenticates.
    func invalidateRedfish() {
        redfishToken = nil
        redfishSessionID = nil
    }

    /// Releases the Redfish session this app created, if any.
    func releaseRedfish() async {
        guard let location = redfishSessionID else { return }
        redfishSessionID = nil
        redfishToken = nil
        await Self.deleteRedfishSession(location: location, profile: profile, password: password)
    }

    private static func createRedfishSession(
        profile: ConnectionProfile,
        password: String
    ) async throws -> (token: String, location: String) {
        let client = try makeClient(profile: profile)
        var request = URLRequest(url: profile.baseURL!.appendingPathComponent("redfish/v1/SessionService/Sessions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: ["UserName": profile.username, "Password": password]
        )
        let (data, response) = try await client.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RackPilotError.protocolFailure("Redfish 会话响应无效")
        }
        guard (200...299).contains(http.statusCode) else {
            throw RackPilotError.httpStatus(http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
        guard let token = http.value(forHTTPHeaderField: "X-Auth-Token"),
              let location = http.value(forHTTPHeaderField: "Location") else {
            throw RackPilotError.protocolFailure("Redfish 会话响应缺少 X-Auth-Token 或 Location")
        }
        return (token, location)
    }

    private static func deleteRedfishSession(
        location: String,
        profile: ConnectionProfile,
        password: String
    ) async {
        guard let base = profile.baseURL else { return }
        // `Location` may be absolute or relative; normalise to a path under the host.
        let path = location.hasPrefix("http")
            ? URL(string: location)?.path ?? location
            : location
        var request = URLRequest(url: base.appendingPathComponent(path.trimmingPrefix(of: "/")))
        request.httpMethod = "DELETE"
        request.setValue(basicAuth(profile: profile, password: password), forHTTPHeaderField: "Authorization")
        guard let client = try? makeClient(profile: profile) else { return }
        _ = try? await client.data(for: request)
    }

    // MARK: - Web

    /// Returns the web session cookie, creating the session only if needed.
    func webCookie() async throws -> String {
        if let webSessionCookie { return webSessionCookie }
        if let task = webLoginTask { return try await task.value }
        let task = Task { try await Self.createWebSession(profile: profile, password: password) }
        webLoginTask = task
        defer { webLoginTask = nil }
        do {
            let cookie = try await task.value
            webSessionCookie = cookie
            return cookie
        } catch {
            webLoginTask = nil
            throw error
        }
    }

    func invalidateWeb() {
        webSessionCookie = nil
    }

    /// Logs the web session out. Safe to call when no session exists.
    func releaseWeb() async {
        guard let cookie = webSessionCookie else { return }
        webSessionCookie = nil
        await Self.logoutWeb(cookie: cookie, profile: profile)
    }

    private static func createWebSession(profile: ConnectionProfile, password: String) async throws -> String {
        guard let base = profile.baseURL else { throw RackPilotError.invalidURL(profile.host) }
        let client = try makeClient(profile: profile)

        // The login page always calls GET /data/logout first (session fixation mitigation);
        // mirroring it keeps the device state machine identical to the browser.
        var logout = URLRequest(url: base.appendingPathComponent("data/logout"))
        logout.httpMethod = "GET"
        _ = try? await client.data(for: logout)

        var request = URLRequest(url: base.appendingPathComponent("data/login"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = "user=\(profile.username.urlFormEncoded)&password=\(password.urlFormEncoded)"
        request.httpBody = Data(body.utf8)

        let (data, response) = try await client.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RackPilotError.protocolFailure("Web 登录响应无效") }
        let xml = String(data: data, encoding: .utf8) ?? ""
        let parsed = WebLoginResponse.parse(xml)

        guard parsed.isSuccess else {
            if parsed.isSessionExhausted { throw WebSessionError.sessionExhausted }
            throw WebSessionError.loginRejected(parsed)
        }
        guard let cookie = http.value(forHTTPHeaderField: "Set-Cookie")?
            .split(separator: ";").first.map(String.init), !cookie.isEmpty else {
            throw WebSessionError.invalidResponse("登录成功但未返回会话 Cookie")
        }
        return cookie
    }

    private static func logoutWeb(cookie: String, profile: ConnectionProfile) async {
        guard let base = profile.baseURL else { return }
        var request = URLRequest(url: base.appendingPathComponent("data/logout"))
        request.httpMethod = "GET"
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        guard let client = try? makeClient(profile: profile) else { return }
        _ = try? await client.data(for: request)
    }

    // MARK: - Teardown

    /// Releases every session this coordinator created.
    ///
    /// Called on disconnect and from `applicationWillTerminate`. Sessions created by
    /// other clients are never touched.
    func releaseAll() async {
        await releaseWeb()
        await releaseRedfish()
    }

    // MARK: - Helpers

    private static func makeClient(profile: ConnectionProfile) throws -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        return URLSession(configuration: configuration, delegate: PinningDelegate(host: profile.host), delegateQueue: nil)
    }

    private static func basicAuth(profile: ConnectionProfile, password: String) -> String {
        "Basic " + Data("\(profile.username):\(password)".utf8).base64EncodedString()
    }
}

// MARK: - TLS pinning

/// Accepts the certificate only when its fingerprint is already pinned for the host.
private final class PinningDelegate: NSObject, URLSessionDelegate {
    private let host: String

    init(host: String) {
        self.host = host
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
        if CertificateTrustStore.shared.isTrusted(fingerprint, for: host) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

// MARK: - String helpers

private extension String {
    /// Percent-encodes a value for an `application/x-www-form-urlencoded` body.
    ///
    /// The login page encodes each character with `encodeURIComponent`, which leaves
    /// `!'()*-._~` unescaped; `CharacterSet.urlQueryAllowed` would additionally keep
    /// `+`, `&` and `=` which would corrupt the body.
    var urlFormEncoded: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }

    func trimmingPrefix(of prefix: String) -> String {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : self
    }
}
