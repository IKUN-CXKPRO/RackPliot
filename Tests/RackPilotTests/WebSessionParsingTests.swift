// SPDX-License-Identifier: Apache-2.0
//
//  WebSessionParsingTests.swift
//  RackPilotTests
//
//  Parsing tests for the iDRAC7 web session layer. Every fixture below is taken
//  verbatim from a real iDRAC7 2.65.65.65 response, with credentials removed.
//

import XCTest
@testable import RackPilot

final class WebSessionParsingTests: XCTestCase {

    // MARK: - Login response

    /// A successful login. Note `status` is `ok` here *and* on failure, so only
    /// `authResult` may be used to decide success.
    func testParsesSuccessfulLogin() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?> <root> <status>ok</status> <authResult>0</authResult> \
        <forwardUrl>index.html?ST1=536a82eecec67acb783133d28c0db2ec,ST2=a59f9965de11f3897a8f22cd309fd04b</forwardUrl> </root>
        """
        let response = WebLoginResponse.parse(xml)
        XCTAssertEqual(response.authResult, 0)
        XCTAssertTrue(response.isSuccess)
        XCTAssertFalse(response.isSessionExhausted)
        XCTAssertEqual(response.forwardURL, "index.html?ST1=536a82eecec67acb783133d28c0db2ec,ST2=a59f9965de11f3897a8f22cd309fd04b")
    }

    /// A wrong password still returns `status=ok`; the old implementation treated
    /// this as success because it only looked for `forwardUrl`, and then navigated
    /// to a token-less `index.html`, which is what produced the login page popup.
    func testWrongPasswordIsNotSuccess() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?> <root> <status>ok</status> <authResult>1</authResult> \
        <blockingTime>0</blockingTime>  <forwardUrl>index.html</forwardUrl>  <errorMsg></errorMsg></root>
        """
        let response = WebLoginResponse.parse(xml)
        XCTAssertEqual(response.authResult, 1)
        XCTAssertFalse(response.isSuccess, "authResult=1 must not be treated as a successful login")
        XCTAssertEqual(response.blockingTime, 0)
    }

    /// `authResult=5` is the RAC0218 condition and needs a dedicated error so the
    /// UI can point the user at session management.
    func testSessionExhaustionIsDetected() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?> <root> <status>ok</status> <authResult>5</authResult> \
        <errorMsg>The maximum number of user sessions has been reached!</errorMsg></root>
        """
        let response = WebLoginResponse.parse(xml)
        XCTAssertEqual(response.authResult, 5)
        XCTAssertFalse(response.isSuccess)
        XCTAssertTrue(response.isSessionExhausted)
        XCTAssertEqual(response.errorMessage, "The maximum number of user sessions has been reached!")
    }

    func testMalformedResponseDoesNotCrash() {
        let response = WebLoginResponse.parse("<html>not xml</html>")
        XCTAssertEqual(response.authResult, -1)
        XCTAssertFalse(response.isSuccess)
    }

    // MARK: - Launch parameters

    private func makeParameters() -> ConsoleLaunchParameters {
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

    /// The viewer URL must match `launchConsole()` in `LaunchConsole.jsesp`.
    func testViewerURLMatchesDeviceFormat() {
        let parameters = makeParameters()
        XCTAssertTrue(parameters.isHTML5, "plugin type 2 is the HTML5 viewer")

        let url = parameters.viewerURL(host: "10.0.0.1")
        XCTAssertNotNil(url)
        let absolute = url!.absoluteString
        XCTAssertTrue(absolute.hasPrefix("https://10.0.0.1/virtualconsolehtml5.html?"), absolute)

        let components = URLComponents(url: url!, resolvingAgainstBaseURL: false)!
        let items = Dictionary(uniqueKeysWithValues: components.queryItems!.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["ipAddr"], "10.0.0.1")
        XCTAssertEqual(items["kvmPort"], "10203")
        XCTAssertEqual(items["vmPriv"], "false")
        XCTAssertEqual(items["title"], "CXKPRO-SERVER")
        XCTAssertEqual(items["lang"], "en")
        XCTAssertEqual(items["aimSession"], "49")
        XCTAssertEqual(items["ST2"], "d8c70d948a4e4e88686b3eb9406bb5bb")
        XCTAssertEqual(items["TokenName"], "ST1")
        XCTAssertEqual(items["TokenKey"], "3167763c1006275c9c8a1341282063c8")
    }

    func testVirtualMediaPrivilegeReflectsSetting() {
        var parameters = makeParameters()
        parameters.virtualMediaPrivilege = true
        let items = URLComponents(url: parameters.viewerURL(host: "h")!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "vmPriv" }?.value, "true")
    }

    /// Without complete tokens no viewer URL may be produced; building one would
    /// send the user straight to the login page again.
    func testIncompleteTokensProduceNoURL() {
        var parameters = makeParameters()
        parameters.tokens.st2 = ""
        XCTAssertFalse(parameters.tokens.isComplete)
        XCTAssertNil(parameters.viewerURL(host: "10.0.0.1"))

        parameters = makeParameters()
        parameters.tokens.aimSession = ""
        XCTAssertNil(parameters.viewerURL(host: "10.0.0.1"))
    }

    func testNonHTML5PluginIsReported() {
        var parameters = makeParameters()
        parameters.pluginType = 1
        XCTAssertFalse(parameters.isHTML5, "plugin type 1 is the Java viewer")
    }

    // MARK: - Privileges

    func testPrivilegeParsing() {
        let json: [String: Any] = [
            "loginToDRAC": "1",
            "configureDRAC": "1",
            "configureUsers": "0",
            "clearLogs": "1",
            "executeServerControlCommands": "1",
            "accessConsoleRedirection": "1",
            "accessVirtualMedia": "1",
            "testAlerts": "1",
            "executeDiagnosticCommands": "1",
        ]
        let privileges = WebSessionPrivileges.parse(json)
        XCTAssertTrue(privileges.accessConsoleRedirection)
        XCTAssertTrue(privileges.accessVirtualMedia)
        XCTAssertFalse(privileges.configureUsers)
    }

    func testPrivilegeParsingAcceptsNumbers() {
        let privileges = WebSessionPrivileges.parse(["accessConsoleRedirection": 1, "clearLogs": 0])
        XCTAssertTrue(privileges.accessConsoleRedirection)
        XCTAssertFalse(privileges.clearLogs)
    }

    func testMissingPrivilegesDefaultToFalse() {
        let privileges = WebSessionPrivileges.parse([:])
        XCTAssertFalse(privileges.accessConsoleRedirection)
    }
}
