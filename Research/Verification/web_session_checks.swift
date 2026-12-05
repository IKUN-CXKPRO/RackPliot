// SPDX-License-Identifier: Apache-2.0
//
//  web_session_checks.swift
//  Standalone assertion runner for the web session layer.
//
//  The Xcode test host cannot start in this environment (sandbox), so the same
//  assertions as Tests/RackPilotTests/WebSessionParsingTests.swift run through this
//  file instead. Run with Research/Verification/run_web_session_checks.sh.
//

import Foundation

var failures = 0
var checks = 0

func expect(_ condition: Bool, _ label: String) {
    checks += 1
    if condition {
        print("PASS  \(label)")
    } else {
        failures += 1
        print("FAIL  \(label)")
    }
}

func expectEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ label: String) {
    checks += 1
    if lhs == rhs {
        print("PASS  \(label)")
    } else {
        failures += 1
        print("FAIL  \(label): \(lhs) != \(rhs)")
    }
}

// MARK: - Login response parsing

let successXML = """
<?xml version="1.0" encoding="UTF-8"?> <root> <status>ok</status> <authResult>0</authResult> \
<forwardUrl>index.html?ST1=536a82eecec67acb783133d28c0db2ec,ST2=a59f9965de11f3897a8f22cd309fd04b</forwardUrl> </root>
"""
let success = WebLoginResponse.parse(successXML)
expectEqual(success.authResult, 0, "success authResult")
expect(success.isSuccess, "authResult 0 is success")
expect(!success.isSessionExhausted, "success is not exhausted")
expectEqual(
    success.forwardURL,
    "index.html?ST1=536a82eecec67acb783133d28c0db2ec,ST2=a59f9965de11f3897a8f22cd309fd04b",
    "success forwardUrl"
)

// status is "ok" on failure too, so authResult is the only valid success signal.
let badPasswordXML = """
<?xml version="1.0" encoding="UTF-8"?> <root> <status>ok</status> <authResult>1</authResult> \
<blockingTime>0</blockingTime>  <forwardUrl>index.html</forwardUrl>  <errorMsg></errorMsg></root>
"""
let badPassword = WebLoginResponse.parse(badPasswordXML)
expectEqual(badPassword.authResult, 1, "bad password authResult")
expect(!badPassword.isSuccess, "authResult 1 must not be success")
expectEqual(badPassword.blockingTime, 0, "blocking time")

let exhaustedXML = """
<?xml version="1.0" encoding="UTF-8"?> <root> <status>ok</status> <authResult>5</authResult> \
<errorMsg>The maximum number of user sessions has been reached!</errorMsg></root>
"""
let exhausted = WebLoginResponse.parse(exhaustedXML)
expectEqual(exhausted.authResult, 5, "exhausted authResult")
expect(!exhausted.isSuccess, "authResult 5 is not success")
expect(exhausted.isSessionExhausted, "authResult 5 is session exhaustion")
expectEqual(exhausted.errorMessage, "The maximum number of user sessions has been reached!", "exhausted message")

let malformed = WebLoginResponse.parse("<html>not xml</html>")
expectEqual(malformed.authResult, -1, "malformed authResult")
expect(!malformed.isSuccess, "malformed is not success")

// MARK: - Viewer URL

func makeParameters() -> ConsoleLaunchParameters {
    ConsoleLaunchParameters(
        kvmPort: 10203,
        pluginType: 2,
        virtualMediaPrivilege: false,
        title: "CXKPRO-SERVER",
        language: "en",
        tokens: WebSessionTokens(
            st2: "d8c70d948a4e4e88686b3eb9406bb5bb",
            tokenName: "ST1",
            tokenKey: "3167763c1006275c9c8a1341282063c8",
            aimSession: "49"
        )
    )
}

let parameters = makeParameters()
expect(parameters.isHTML5, "plugin type 2 is HTML5")

guard let viewerURL = parameters.viewerURL(host: "10.0.0.1") else {
    print("FAIL  viewer URL could not be built")
    exit(1)
}
expect(
    viewerURL.absoluteString.hasPrefix("https://10.0.0.1/virtualconsolehtml5.html?"),
    "viewer URL path"
)
let queryItems = Dictionary(
    uniqueKeysWithValues: URLComponents(url: viewerURL, resolvingAgainstBaseURL: false)!
        .queryItems!.map { ($0.name, $0.value ?? "") }
)
expectEqual(queryItems["ipAddr"], "10.0.0.1", "ipAddr")
expectEqual(queryItems["kvmPort"], "10203", "kvmPort")
expectEqual(queryItems["vmPriv"], "false", "vmPriv")
expectEqual(queryItems["title"], "CXKPRO-SERVER", "title")
expectEqual(queryItems["lang"], "en", "lang")
expectEqual(queryItems["aimSession"], "49", "aimSession")
expectEqual(queryItems["ST2"], "d8c70d948a4e4e88686b3eb9406bb5bb", "ST2")
expectEqual(queryItems["TokenName"], "ST1", "TokenName")
expectEqual(queryItems["TokenKey"], "3167763c1006275c9c8a1341282063c8", "TokenKey")

var withMedia = makeParameters()
withMedia.virtualMediaPrivilege = true
let mediaItems = URLComponents(url: withMedia.viewerURL(host: "h")!, resolvingAgainstBaseURL: false)!.queryItems!
expectEqual(mediaItems.first { $0.name == "vmPriv" }?.value, "true", "vmPriv true")

var missingST2 = makeParameters()
missingST2.tokens.st2 = ""
expect(!missingST2.tokens.isComplete, "missing ST2 is incomplete")
expect(missingST2.viewerURL(host: "10.0.0.1") == nil, "missing ST2 yields no URL")

var missingSession = makeParameters()
missingSession.tokens.aimSession = ""
expect(missingSession.viewerURL(host: "10.0.0.1") == nil, "missing aimSession yields no URL")

var javaPlugin = makeParameters()
javaPlugin.pluginType = 1
expect(!javaPlugin.isHTML5, "plugin type 1 is Java")

// MARK: - Privileges

let privileges = WebSessionPrivileges.parse([
    "loginToDRAC": "1",
    "configureDRAC": "1",
    "configureUsers": "0",
    "clearLogs": "1",
    "executeServerControlCommands": "1",
    "accessConsoleRedirection": "1",
    "accessVirtualMedia": "1",
    "testAlerts": "1",
    "executeDiagnosticCommands": "1",
])
expect(privileges.accessConsoleRedirection, "console redirection privilege")
expect(privileges.accessVirtualMedia, "virtual media privilege")
expect(!privileges.configureUsers, "configureUsers is false")

let numericPrivileges = WebSessionPrivileges.parse(["accessConsoleRedirection": 1, "clearLogs": 0])
expect(numericPrivileges.accessConsoleRedirection, "numeric privilege true")
expect(!numericPrivileges.clearLogs, "numeric privilege false")

let emptyPrivileges = WebSessionPrivileges.parse([:])
expect(!emptyPrivileges.accessConsoleRedirection, "missing privilege defaults to false")

print(failures == 0 ? "ALL PASS (\(checks) checks)" : "FAILURES: \(failures)/\(checks)")
exit(failures == 0 ? 0 : 1)
