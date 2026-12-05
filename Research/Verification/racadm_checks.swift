// SPDX-License-Identifier: Apache-2.0
//
//  racadm_checks.swift
//  Standalone assertion runner for the RACADM parsers.
//
//  Fixtures are verbatim output captured from a Dell PowerEdge R720xd with iDRAC7
//  2.65.65.65 (identifiers removed). Run with
//  Research/Verification/run_racadm_checks.sh.
//

import Foundation

var failures = 0
var checks = 0

func expect(_ condition: Bool, _ label: String) {
    checks += 1
    if condition { print("PASS  \(label)") } else { failures += 1; print("FAIL  \(label)") }
}

func expectEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ label: String) {
    checks += 1
    if lhs == rhs { print("PASS  \(label)") } else { failures += 1; print("FAIL  \(label): \(lhs) != \(rhs)") }
}

// MARK: - Sensor parsing

let sensorOutput = """
Sensor Type : POWER
<Sensor Name>                   <Status>                 <Type>
PS1 Status                      Present                  AC
PS2 Status                      Present                  AC

Sensor Type : TEMPERATURE
<Sensor Name>            <Status>    <Reading> <lc> <uc>  <lnc>[R/W]  <unc>[R/W]
[Key = iDRAC.Embedded.1#SystemBoardInletTemp]
System Board Inlet Temp       Ok      26C      -7C  47C      3C [Y]      42C [Y]

[Key = iDRAC.Embedded.1#SystemBoardExhaustTemp]
System Board Exhaust Temp     Ok      33C      3C   75C      8C [N]      70C [N]

[Key = iDRAC.Embedded.1#CPU1Temp]
CPU1 Temp                     Unknown NA       NA   NA       NA          NA

[Key = iDRAC.Embedded.1#CPU2Temp]
CPU2 Temp                     Unknown NA       NA   NA       NA          NA
"""

let sensors = RACADMClient.parseSensors(sensorOutput)
expectEqual(sensors.count, 6, "sensor count")

let inlet = sensors.first { $0.name == "System Board Inlet Temp" }
expect(inlet != nil, "inlet sensor found")
expectEqual(inlet?.key, "iDRAC.Embedded.1#SystemBoardInletTemp", "inlet key")
expectEqual(inlet?.type, "TEMPERATURE", "inlet type")
expectEqual(inlet?.status, "Ok", "inlet status")
expectEqual(inlet?.reading, "26C", "inlet reading")
expectEqual(inlet?.celsius, 26.0, "inlet celsius")
expect(inlet?.thresholdsWritable == true, "inlet thresholds writable")
expect(inlet?.isAvailable == true, "inlet available")
expectEqual(inlet?.lowerCritical, "-7C", "inlet lower critical")
expectEqual(inlet?.upperCritical, "47C", "inlet upper critical")
expectEqual(inlet?.lowerNonCritical, "3C", "inlet lower non critical")
expectEqual(inlet?.upperNonCritical, "42C", "inlet upper non critical")

let exhaust = sensors.first { $0.name == "System Board Exhaust Temp" }
expectEqual(exhaust?.celsius, 33.0, "exhaust celsius")
expect(exhaust?.thresholdsWritable == false, "exhaust thresholds read only")

// A powered-off host reports Unknown/NA; these must not be treated as readings.
let cpu1 = sensors.first { $0.name == "CPU1 Temp" }
expect(cpu1 != nil, "cpu1 sensor found")
expectEqual(cpu1?.status, "Unknown", "cpu1 status")
expectEqual(cpu1?.celsius, nil, "cpu1 reading unavailable")
expect(cpu1?.isAvailable == false, "cpu1 not available")

let ps1 = sensors.first { $0.name == "PS1 Status" }
expect(ps1 != nil, "power supply sensor found")
expectEqual(ps1?.type, "POWER", "power supply type")
expectEqual(ps1?.status, "Present", "power supply status")

// Header lines must never become sensors.
expect(!sensors.contains { $0.name.contains("<") }, "header rows skipped")

// MARK: - Session parsing

let sessionOutput = """
---------------------------------------------------------------------------
57    SSH               root                                         10.0.0.16 12/06/2026 04:03:57
58    GUI               root                                         10.0.0.20 12/06/2026 04:10:11
"""

let sessions = RACADMClient.parseSessions(sessionOutput)
expectEqual(sessions.count, 2, "session count")
expectEqual(sessions[0].sessionID, "57", "first session id")
expectEqual(sessions[0].type, "SSH", "first session type")
expectEqual(sessions[0].userName, "root", "first session user")
expectEqual(sessions[0].clientAddress, "10.0.0.16", "first session address")
expectEqual(sessions[0].loginTime, "12/06/2026 04:03:57", "first session time")
expectEqual(sessions[1].type, "GUI", "second session type")

// The separator line and prose must be ignored.
expectEqual(RACADMClient.parseSessions("---").count, 0, "separator ignored")
expectEqual(RACADMClient.parseSessions("").count, 0, "empty output")

// MARK: - Error detection

expectEqual(
    RACADMClient.extractError("RAC1168: The RACADM \"getconfig\" command will be deprecated"),
    "RAC1168: The RACADM \"getconfig\" command will be deprecated",
    "RAC error extracted"
)
expectEqual(
    RACADMClient.extractError("ERROR: Invalid subcommand specified."),
    "ERROR: Invalid subcommand specified.",
    "ERROR line extracted"
)
expect(RACADMClient.extractError("Firmware Version        = 2.65.65.65") == nil, "no false error")
expect(RACADMClient.extractError("") == nil, "empty is not an error")

// MARK: - Key/value parsing

let keyValues = RACADMClient.parseKeyValues("""
cfgServerBootOnce=1
cfgServerFirstBootDevice=No-Override

RAC Information:
""")
expectEqual(keyValues.count, 2, "key value count")
expectEqual(keyValues[0].key, "cfgServerBootOnce", "first key")
expectEqual(keyValues[0].value, "1", "first value")
expectEqual(keyValues[1].key, "cfgServerFirstBootDevice", "second key")
expectEqual(keyValues[1].value, "No-Override", "second value")

// Values containing '=' must survive.
let withEquals = RACADMClient.parseKeyValues("key = a=b")
expectEqual(withEquals.first?.value, "a=b", "value containing equals")

// MARK: - Control sequence stripping

expectEqual(
    SSHCommandResult.stripControlSequences("line1\r\nline2"),
    "line1\nline2",
    "carriage returns removed"
)
expectEqual(
    SSHCommandResult.stripControlSequences("\u{1B}[0;32mOK\u{1B}[0m"),
    "OK",
    "ansi colour removed"
)
expectEqual(
    SSHCommandResult.stripControlSequences("plain"),
    "plain",
    "plain text unchanged"
)

print(failures == 0 ? "ALL PASS (\(checks) checks)" : "FAILURES: \(failures)/\(checks)")
exit(failures == 0 ? 0 : 1)
