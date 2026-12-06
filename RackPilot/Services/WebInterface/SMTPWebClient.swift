// SPDX-License-Identifier: Apache-2.0

import Foundation

struct SMTPSettings: Sendable, Equatable {
    var address = ""
    var port = 25
    var authentication = false
    var username = ""
    var password = ""
}

/// The firmware exposes SMTP authentication only through its legacy Web interface.
/// One isolated cookie store is reused and explicitly logged out with the connection.
actor SMTPWebClient {
    private let client: HTTPClient
    private let username: String
    private let password: String
    private var token: String?
    private var loginTask: Task<String, Error>?

    init(baseURL: URL, username: String, password: String) {
        client = HTTPClient(baseURL: baseURL)
        self.username = username
        self.password = password
    }

    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")) ?? ""
    }

    private func authenticate() async throws -> String {
        if let token { return token }
        if let loginTask { return try await loginTask.value }
        let task = Task { [client, username, password] in
            let body = "user=\(Self.encode(username))&password=\(Self.encode(password))"
            let response = try await client.request(path: "/data/login", method: "POST",
                headers: ["Content-Type":"application/x-www-form-urlencoded"], body: Data(body.utf8)).validated()
            let login = WebLoginResponse.parse(response.text)
            guard login.isSuccess else { throw WebSessionError.loginRejected(login) }
            guard let range = login.forwardURL.range(of: "ST2="),
                  let token = login.forwardURL[range.upperBound...].split(whereSeparator: { $0 == "," || $0 == "&" }).first,
                  !token.isEmpty else { throw WebSessionError.missingLaunchParameter("ST2") }
            return String(token)
        }
        loginTask = task
        defer { loginTask = nil }
        let token = try await task.value
        self.token = token
        return token
    }

    func read() async throws -> SMTPSettings {
        let token = try await authenticate()
        let fields = ["alert_bool_smtp_auth_enable", "alert_str_smtp_user", "alert_str_smtp_address", "alert_smtp_port"]
        let response = try await client.request(path: "/data", headers: ["ST2":token], query: [URLQueryItem(name: "get", value: fields.joined(separator: ","))]).validated()
        let values = try WebFieldValues.parse(response.body)
        guard values["status"] == "ok", let rawPort = values["alert_smtp_port"], let port = Int(rawPort),
              let address = values["alert_str_smtp_address"], let auth = values["alert_bool_smtp_auth_enable"],
              let user = values["alert_str_smtp_user"] else { throw WebSessionError.invalidResponse("SMTP 配置缺少字段。") }
        return SMTPSettings(address: address, port: port, authentication: auth == "1", username: user)
    }

    func save(_ settings: SMTPSettings) async throws {
        guard (1...65535).contains(settings.port), !settings.address.isEmpty,
              !settings.authentication || !settings.username.isEmpty else { throw RackPilotError.unsupported("SMTP 地址、端口或认证用户名无效。") }
        let token = try await authenticate()
        // SMTP port uses the firmware's configgroup endpoint; auth uses postset.
        let data = try JSONSerialization.data(withJSONObject: ["iDRAC.RemoteHosts":["SMTPPort":String(settings.port)]])
        _ = try await client.request(path: "/sysmgmt/2012/server/configgroup/iDRAC.RemoteHosts", method: "PUT",
             headers: ["ST2":token, "X_SYSMGMT_OPTIMIZE":"true", "Content-Type":"application/json"], body: data).validated()
        var fields = ["alert_bool_smtp_auth_enable":settings.authentication ? "1" : "0",
                      "alert_str_smtp_user":settings.username, "alert_str_smtp_address":settings.address]
        // Blank means preserve the existing password; secrets never enter readback or logs.
        if !settings.password.isEmpty { fields["alert_str_smtp_password"] = settings.password }
        let body = "data=" + fields.keys.sorted().map { "\($0):\(Self.encode(fields[$0]!))" }.joined(separator: ",")
        let response = try await client.request(path: "/postset", method: "POST",
            headers: ["ST2":token, "Content-Type":"application/x-www-form-urlencoded"], body: Data(body.utf8),
            query: [URLQueryItem(name: "trapmail", value: nil)]).validated()
        let result = try WebFieldValues.parse(response.body)
        guard result["status"] == "ok" else { throw WebSessionError.invalidResponse("设备未确认 SMTP 保存。") }
        let actual = try await read()
        guard actual.address == settings.address, actual.port == settings.port,
              actual.authentication == settings.authentication, actual.username == settings.username else {
            throw RackPilotError.operationFailed("SMTP 已提交，但配置回读不一致，请刷新检查。")
        }
    }

    func logout() async {
        guard token != nil else { return }
        _ = try? await client.request(path: "/data/logout", headers: ["ST2":token!])
        token = nil
    }
}

final class WebFieldValues: NSObject, XMLParserDelegate {
    private var values: [String: String] = [:]
    private var current = ""
    private var text = ""
    static func parse(_ data: Data) throws -> [String: String] {
        let delegate = WebFieldValues()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else { throw WebSessionError.invalidResponse("XML 格式无效。") }
        return delegate.values
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) { current = elementName; text = "" }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if elementName == current { values[elementName] = text }
        current = ""; text = ""
    }
}
