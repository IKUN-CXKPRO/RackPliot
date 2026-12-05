// SPDX-License-Identifier: Apache-2.0
//
//  RedfishClient.swift
//  RackPilot
//
//  Redfish transport + session lifecycle. All iDRAC7 Redfish traffic goes through
//  this type; higher level services never build URLs or headers themselves.
//

import Foundation

actor RedfishClient {
    struct Credentials: Sendable {
        var username: String
        var password: String
    }

    let http: HTTPClient
    private(set) var credentials: Credentials
    private var preferSessionAuth: Bool
    private var sessionToken: String?
    private var sessionLocation: String?
    private(set) var serviceRoot: JSONValue?

    /// In-flight re-authentication, shared by all concurrent callers.
    ///
    /// Without this, every request that hits a 401 at the same moment would create
    /// its own session. iDRAC7 allows only 8 sessions, so a refresh storm exhausted
    /// the device and produced `RAC0218: maximum number of user sessions reached`.
    private var reauthTask: Task<Void, Error>?

    /// Locations of sessions created by this client and not yet released.
    private var ownedLocations: Set<String> = []

    /// Locations of sessions this client currently owns.
    var ownedSessionLocations: [String] { ownedLocations.sorted() }

    /// Remaining re-authentication attempts for the current request chain.
    ///
    /// Reset on every top-level call so a permanently failing credential cannot
    /// spin forever, but a long-lived connection can still recover later.
    private var reauthBudget = 2

    /// Cached reads, so page navigation does not re-request every collection.
    private let cache = ResponseCache()

    /// Cache statistics, surfaced by the diagnostics page.
    var cacheStatistics: (hits: Int, misses: Int, count: Int) {
        get async { await cache.statistics }
    }

    init(baseURL: URL, credentials: Credentials, preferSessionAuth: Bool = true, timeout: TimeInterval = 30) {
        self.http = HTTPClient(baseURL: baseURL, timeout: timeout)
        self.credentials = credentials
        self.preferSessionAuth = preferSessionAuth
    }

    var isAuthenticated: Bool { sessionToken != nil || !credentials.username.isEmpty }

    // MARK: - Session lifecycle

    /// Authenticates. Tries a Redfish session first, then falls back to HTTP Basic,
    /// because iDRAC7 firmware revisions differ in session support.
    func authenticate() async throws {
        if preferSessionAuth {
            do {
                try await createSession()
                serviceRoot = try? await get("/redfish/v1/")
                return
            } catch let error as RackPilotError where error.requiresReauthentication {
                throw error
            } catch {
                sessionToken = nil
                sessionLocation = nil
            }
        }
        // Basic auth probe.
        let response = try await send(path: "/redfish/v1/", method: "GET", body: nil, allowReauth: false)
        serviceRoot = try decode(response)
    }

    private func createSession() async throws {
        let payload: [String: Any] = [
            "UserName": credentials.username,
            "Password": credentials.password,
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let response = try await send(
            path: "/redfish/v1/SessionService/Sessions",
            method: "POST",
            body: body,
            allowReauth: false
        )
        guard let token = response.header("X-Auth-Token") else {
            throw RackPilotError.protocolFailure("会话创建成功但未返回 X-Auth-Token")
        }
        sessionToken = token
        sessionLocation = response.header("Location")
        if let location = sessionLocation {
            ownedLocations.insert(Self.normalize(location))
        }
    }

    func logout() async {
        await releaseSessionQuietly()
    }

    // MARK: - Verbs

    func get(_ path: String, expand: Int? = nil) async throws -> JSONValue {
        beginRequest()
        var query: [URLQueryItem] = []
        if let expand { query.append(URLQueryItem(name: "$expand", value: ".($levels=\(expand))")) }
        return try await get(path, query: query)
    }

    /// GET with explicit OData query parameters (`$top`, `$skip`, `$filter`, ...).
    func get(_ path: String, query: [URLQueryItem]) async throws -> JSONValue {
        beginRequest()
        let normalized = Self.normalize(path)
        let key = Self.cacheKey(path: normalized, query: query)
        if query.isEmpty, let cached = await cache.value(for: key) {
            return cached
        }
        let response = try await send(path: normalized, method: "GET", body: nil, query: query)
        let value = try decode(response)
        // Only unfiltered reads are cached: a query such as $skip returns a slice and
        // must never be served for a different page of the same collection.
        if query.isEmpty {
            await cache.store(value, for: key)
        }
        return value
    }

    /// Clears cached reads, used when the connection changes.
    func clearCache() async {
        await cache.removeAll()
    }

    private static func cacheKey(path: String, query: [URLQueryItem]) -> String {
        guard !query.isEmpty else { return path }
        let suffix = query
            .map { "\($0.name)=\($0.value ?? "")" }
            .sorted()
            .joined(separator: "&")
        return path + "?" + suffix
    }

    func resource(_ path: String, expand: Int? = nil) async throws -> RedfishResource {
        beginRequest()
        return RedfishResource(path: Self.normalize(path), json: try await get(path, expand: expand))
    }

    func collection(_ path: String) async throws -> RedfishCollection {
        RedfishCollection(path: Self.normalize(path), json: try await get(path))
    }

    /// Fetches every member of a collection concurrently.
    func members(_ path: String, limit: Int = 512) async throws -> [RedfishResource] {
        let collection = try await collection(path)
        let paths = Array(collection.members.prefix(limit))
        return await withTaskGroup(of: RedfishResource?.self) { group in
            for member in paths {
                group.addTask { try? await self.resource(member) }
            }
            var result: [RedfishResource] = []
            for await item in group where item != nil { result.append(item!) }
            return result.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
    }

    /// Fetches a set of independent resources concurrently.
    func resources(_ paths: [String]) async -> [String: RedfishResource] {
        await withTaskGroup(of: (String, RedfishResource?).self) { group in
            for path in paths {
                group.addTask { (path, try? await self.resource(path)) }
            }
            var result: [String: RedfishResource] = [:]
            for await (path, resource) in group {
                if let resource { result[path] = resource }
            }
            return result
        }
    }

    @discardableResult
    func post(_ path: String, json: [String: Any]) async throws -> JSONValue {
        beginRequest()
        await cache.invalidate(prefix: Self.parentPath(of: path))
        let body = try JSONSerialization.data(withJSONObject: json)
        let response = try await send(path: Self.normalize(path), method: "POST", body: body)
        return (try? decode(response)) ?? .null
    }

    @discardableResult
    func patch(_ path: String, json: [String: Any]) async throws -> JSONValue {
        beginRequest()
        await cache.invalidate(prefix: Self.parentPath(of: path))
        let body = try JSONSerialization.data(withJSONObject: json)
        let response = try await send(path: Self.normalize(path), method: "PATCH", body: body)
        return (try? decode(response)) ?? .null
    }

    @discardableResult
    func delete(_ path: String) async throws -> JSONValue {
        beginRequest()
        await cache.invalidate(prefix: Self.parentPath(of: path))
        let response = try await send(path: Self.normalize(path), method: "DELETE", body: nil)
        return (try? decode(response)) ?? .null
    }

    /// Invokes a Redfish action target.
    @discardableResult
    func invoke(_ target: String, json: [String: Any] = [:]) async throws -> JSONValue {
        try await post(target, json: json)
    }

    // MARK: - Transport

    private func send(
        path: String,
        method: String,
        body: Data?,
        query: [URLQueryItem] = [],
        allowReauth: Bool = true
    ) async throws -> HTTPResponse {
        var headers: [String: String] = [
            "Accept": "application/json",
            "OData-Version": "4.0",
        ]
        if let body {
            headers["Content-Type"] = "application/json"
            _ = body
        }
        if let sessionToken {
            headers["X-Auth-Token"] = sessionToken
        } else {
            let raw = "\(credentials.username):\(credentials.password)"
            headers["Authorization"] = "Basic " + Data(raw.utf8).base64EncodedString()
        }

        let response: HTTPResponse
        do {
            response = try await http.request(path: path, method: method, headers: headers, body: body, query: query)
        } catch let error as RackPilotError {
            if case .unauthorized = error, allowReauth, sessionToken != nil {
                try await reauthenticate()
                return try await send(path: path, method: method, body: body, query: query, allowReauth: false)
            }
            throw error
        }

        if response.status == 401, allowReauth {
            if sessionToken != nil {
                try await reauthenticate()
                return try await send(path: path, method: method, body: body, query: query, allowReauth: false)
            }
            throw RackPilotError.unauthorized
        }
        if response.status == 403 { throw RackPilotError.forbidden }
        if response.status == 404 { throw RackPilotError.notFound(path) }
        if !(200 ..< 300).contains(response.status) {
            throw redfishError(from: response, fallbackStatus: response.status)
        }
        return response
    }

    /// Re-authenticates after a 401.
    ///
    /// The previous session is deleted *before* a new one is created; skipping that
    /// step leaks one session slot per 401 until the device refuses all logins.
    private func reauthenticate() async throws {
        if let existing = reauthTask {
            return try await existing.value
        }
        guard reauthBudget > 0 else {
            throw RackPilotError.unauthorized
        }
        reauthBudget -= 1

        let task = Task { [weak self] in
            guard let self else { return }
            await self.releaseSessionQuietly()
            try await self.authenticate()
        }
        reauthTask = task
        defer { reauthTask = nil }
        try await task.value
    }

    /// Deletes the current session without triggering re-authentication.
    private func releaseSessionQuietly() async {
        guard let location = sessionLocation else {
            sessionToken = nil
            return
        }
        let normalized = Self.normalize(location)
        sessionLocation = nil
        sessionToken = nil
        _ = try? await send(path: normalized, method: "DELETE", body: nil, allowReauth: false)
        ownedLocations.remove(normalized)
    }

    /// Parent path of a member, so a write also drops its collection.
    private static func parentPath(of path: String) -> String {
        let normalized = normalize(path)
        guard let index = normalized.lastIndex(of: "/"), index != normalized.startIndex else {
            return normalized
        }
        return String(normalized[..<index])
    }

    /// Restores the re-authentication budget. Called at the start of each top-level request.
    private func beginRequest() {
        reauthBudget = 2
    }

    private func decode(_ response: HTTPResponse) throws -> JSONValue {
        guard !response.body.isEmpty else { return .object([:]) }
        do {
            return try JSONDecoder().decode(JSONValue.self, from: response.body)
        } catch {
            throw RackPilotError.decoding(String(response.text.prefix(300)))
        }
    }

    private func redfishError(from response: HTTPResponse, fallbackStatus: Int) -> RackPilotError {
        if let value = try? JSONDecoder().decode(JSONValue.self, from: response.body),
           let error = value["error"] {
            let code = error.string(at: "code") ?? "unknown"
            let message = error.string(at: "message") ?? response.text
            let resolution = error["@Message.ExtendedInfo"]?.arrayValue?
                .compactMap { $0.string(at: "Resolution") }.first
            return .redfishError(code: code, message: message, resolution: resolution)
        }
        return .httpStatus(fallbackStatus, body: response.text)
    }

    /// Normalizes absolute Redfish URLs (as returned by the device) to paths.
    static func normalize(_ path: String) -> String {
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            if let url = URL(string: path) {
                let value = url.path
                return value.isEmpty ? "/" : value
            }
        }
        return path.hasPrefix("/") ? path : "/" + path
    }
}
