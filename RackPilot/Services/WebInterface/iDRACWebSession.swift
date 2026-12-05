// SPDX-License-Identifier: Apache-2.0
//
//  iDRACWebSession.swift
//  RackPilot
//
//  iDRAC7 web (GUI) session model.
//
//  The web UI and the Redfish API are two completely independent session systems:
//  a Redfish `X-Auth-Token` grants nothing to `/data/login`, and the web cookie
//  `-http-session-` grants nothing to `/redfish/v1`. Anything that has to drive the
//  HTML5 console therefore needs a web session, and must release it again or the
//  device runs out of slots (`RAC0218: maximum number of user sessions reached`).
//

import Foundation

/// Result of `POST /data/login`.
///
/// Verified on iDRAC7 2.65.65.65: `status` is `ok` even for a wrong password, so
/// `authResult` is the only reliable success indicator.
struct WebLoginResponse: Equatable {
    /// `0` means success. `1` is a bad credential, `5` is "maximum sessions reached".
    var authResult: Int
    var forwardURL: String
    var errorMessage: String
    var blockingTime: Int

    var isSuccess: Bool { authResult == 0 }

    /// True when the device refused the login because every session slot is taken.
    var isSessionExhausted: Bool { authResult == 5 }

    static func parse(_ xml: String) -> WebLoginResponse {
        func value(_ tag: String) -> String {
            guard let range = xml.range(of: "<\(tag)>") else { return "" }
            let rest = xml[range.upperBound...]
            guard let end = rest.range(of: "</\(tag)>") else { return "" }
            return String(rest[..<end.lowerBound])
        }
        return WebLoginResponse(
            authResult: Int(value("authResult")) ?? -1,
            forwardURL: value("forwardUrl"),
            errorMessage: value("errorMsg"),
            blockingTime: Int(value("blockingTime")) ?? 0
        )
    }
}

/// Errors specific to the web session layer.
enum WebSessionError: LocalizedError {
    case notAuthenticated
    case loginRejected(WebLoginResponse)
    case sessionExhausted
    case missingLaunchParameter(String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .notAuthenticated:
            return "尚未建立 Web 会话。"
        case let .loginRejected(response):
            return "iDRAC Web 登录被拒绝（authResult=\(response.authResult)）：\(response.errorMessage)"
        case .sessionExhausted:
            return "iDRAC 会话数已达上限（RAC0218）。请在「会话管理」中释放不再使用的会话。"
        case let .missingLaunchParameter(name):
            return "控制台启动参数缺失：\(name)"
        case let .invalidResponse(detail):
            return "iDRAC Web 响应无法解析：\(detail)"
        }
    }
}

/// Session tokens the HTML5 console URL requires.
struct WebSessionTokens: Equatable {
    /// `top.TOKEN_VALUE`, sent as the `ST2` query parameter.
    var st2: String
    /// `top.TOKEN_NAME1`, always `ST1` on iDRAC7.
    var tokenName: String
    /// `top.TOKEN_VALUE1`, sent as the `TokenKey` query parameter.
    var tokenKey: String
    /// `getSsnVar.aimSession`, the numeric web session id.
    var aimSession: String

    /// True when every token required to build a console URL is present.
    var isComplete: Bool {
        !st2.isEmpty && !tokenName.isEmpty && !tokenKey.isEmpty && !aimSession.isEmpty
    }
}

/// Properties required to build the HTML5 console URL.
struct ConsoleLaunchParameters: Equatable {
    /// `aimGetIntProp.rp_int_apcp_port`, e.g. 10203.
    var kvmPort: Int
    /// `aimGetIntProp.gui_kvm_plugin_type`: 0 = ActiveX, 1 = Java, 2 = HTML5.
    var pluginType: Int
    /// Whether virtual media may be attached from the viewer.
    var virtualMediaPrivilege: Bool
    /// Window title, derived from the iDRAC host name.
    var title: String
    /// UI language, e.g. `en`.
    var language: String
    var tokens: WebSessionTokens

    /// The HTML5 viewer is the only plugin type that works without Java or ActiveX.
    var isHTML5: Bool { pluginType == 2 }

    /// Builds the exact URL `launchConsole()` in `LaunchConsole.jsesp` opens.
    ///
    /// Verified shape (iDRAC7 2.65.65.65, plugin type 2):
    /// `virtualconsolehtml5.html?ipAddr=..&kvmPort=..&vmPriv=..&title=..&lang=..&aimSession=..&ST2=..&TokenName=..&TokenKey=..`
    func viewerURL(host: String, scheme: String = "https") -> URL? {
        guard tokens.isComplete else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = "/virtualconsolehtml5.html"
        components.queryItems = [
            URLQueryItem(name: "ipAddr", value: host),
            URLQueryItem(name: "kvmPort", value: String(kvmPort)),
            URLQueryItem(name: "vmPriv", value: virtualMediaPrivilege ? "true" : "false"),
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "lang", value: language),
            URLQueryItem(name: "aimSession", value: tokens.aimSession),
            URLQueryItem(name: "ST2", value: tokens.st2),
            URLQueryItem(name: "TokenName", value: tokens.tokenName),
            URLQueryItem(name: "TokenKey", value: tokens.tokenKey),
        ]
        return components.url
    }
}

/// Privilege bitmask reported by `/session?getSsnVar=...`.
struct WebSessionPrivileges: Equatable {
    var loginToDRAC: Bool
    var configureDRAC: Bool
    var configureUsers: Bool
    var clearLogs: Bool
    var executeServerControlCommands: Bool
    var accessConsoleRedirection: Bool
    var accessVirtualMedia: Bool
    var testAlerts: Bool
    var executeDiagnosticCommands: Bool

    static func parse(_ json: [String: Any]) -> WebSessionPrivileges {
        func flag(_ key: String) -> Bool {
            guard let raw = json[key] else { return false }
            if let number = raw as? NSNumber { return number.intValue != 0 }
            if let text = raw as? String { return text == "1" || text.lowercased() == "true" }
            return false
        }
        return WebSessionPrivileges(
            loginToDRAC: flag("loginToDRAC"),
            configureDRAC: flag("configureDRAC"),
            configureUsers: flag("configureUsers"),
            clearLogs: flag("clearLogs"),
            executeServerControlCommands: flag("executeServerControlCommands"),
            accessConsoleRedirection: flag("accessConsoleRedirection"),
            accessVirtualMedia: flag("accessVirtualMedia"),
            testAlerts: flag("testAlerts"),
            executeDiagnosticCommands: flag("executeDiagnosticCommands")
        )
    }
}
