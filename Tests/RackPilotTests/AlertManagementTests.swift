// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import RackPilot

final class AlertManagementTests: XCTestCase {
    func testParsesPermittedCapabilitiesAndRecurrence() throws {
        let records = AlertPolicy.parse("""
        [idrac.alert.1]
        Event ID = 1001
        category = system
        severity = warning
        Sub-Cat Desc = Temperature Statistics
        Sub-Category = TMPS
        Recurrence = Disabled
        Filter Actions = none
        Permitted Filter Actions = none
        Notifications = OSLog, redfish-events
        Permitted Notifications = OSLog, redfish-events, email
        [idrac.alert.2]
        Event ID = 1002
        category = storage
        severity = critical
        Sub-Cat Desc = Physical Disk
        Sub-Category = PDR
        Filter Actions = none
        Permitted Filter Actions = poweroff, powercycle
        Notifications = none
        Permitted Notifications = snmp, email
        """)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[0].descriptor, "idrac.alert.system.tmps.warning")
        XCTAssertEqual(records[0].recurrence, 0)
        XCTAssertEqual(records[0].notifications, ["oslog", "redfish-events"])
        XCTAssertEqual(records[0].permittedActions, [])
        XCTAssertNil(records[1].recurrence)
        XCTAssertEqual(records[1].permittedActions, ["poweroff", "powercycle"])
        XCTAssertTrue(records[1].notifications.isEmpty)
    }

    func testMalformedOrUnrelatedOutputDoesNotInventPolicies() {
        XCTAssertTrue(AlertPolicy.parse("ERROR: not supported").isEmpty)
        XCTAssertTrue(AlertPolicy.parse("[idrac.alert.1]\ncategory = system").isEmpty)
    }

    func testSSHArgumentsCannotInjectShellCommands() {
        XCTAssertFalse(RACADMArgument.isIdentifier("iDRAC.SNMP; reboot"))
        XCTAssertFalse(RACADMArgument.isIdentifier("iDRAC.SNMP\nreboot"))
        XCTAssertTrue(RACADMArgument.isIdentifier("iDRAC.SNMP.Alert.1"))
        XCTAssertEqual(RACADMArgument.quote("a'b$(reboot);&"), "'a'\\''b$(reboot);&'")
    }

    func testAlertTestsValidateTargets() {
        XCTAssertEqual(iDRACService.AlertTest.email(4).command, "testemail -i 4")
        XCTAssertNil(iDRACService.AlertTest.email(5).command)
        XCTAssertNil(iDRACService.AlertTest.snmp(0).command)
        XCTAssertEqual(iDRACService.AlertTest.snmp(8).command, "testtrap -i 8")
        XCTAssertEqual(iDRACService.AlertTest.event("tmp010").command, "eventfilters test -i TMP010")
        XCTAssertNil(iDRACService.AlertTest.event("TMP010;reboot").command)
    }

    func testXMLFieldsDecodeEscapedValuesWithoutEntities() throws {
        let values = try WebFieldValues.parse(Data("<root><alert_str_smtp_user>a&amp;b</alert_str_smtp_user><status>ok</status></root>".utf8))
        XCTAssertEqual(values["alert_str_smtp_user"], "a&b")
        XCTAssertEqual(values["status"], "ok")
        XCTAssertThrowsError(try WebFieldValues.parse(Data("<html>broken".utf8)))
    }

    func testSMTPFormEncodingProtectsDelimiters() {
        XCTAssertEqual(SMTPWebClient.encode("a+b&c=d,e:f%"), "a%2Bb%26c%3Dd%2Ce%3Af%25")
        XCTAssertEqual(SMTPWebClient.encode("中文"), "%E4%B8%AD%E6%96%87")
    }
}
