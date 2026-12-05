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
SSNID Type      User                          IP Address Login Date/Time
---------------------------------------------------------------------------
95    REDFISH   root                          10.0.0.16 12/06/2026 04:53:58
96    GUI       root                          10.0.0.16 12/06/2026 04:55:01
101   GUI       root                          10.0.0.16 05:02:56
108   SSH       root                          10.0.0.16 05:07:48
"""

let sessions = RACADMClient.parseSessions(sessionOutput)
// The header row must not become a session.
expectEqual(sessions.count, 4, "session count")
expectEqual(sessions[0].sessionID, "95", "first session id")
expectEqual(sessions[0].type, "REDFISH", "redfish session type")
expectEqual(sessions[0].userName, "root", "first session user")
expectEqual(sessions[0].clientAddress, "10.0.0.16", "first session address")
expectEqual(sessions[0].loginTime, "12/06/2026 04:53:58", "first session time")

// A row whose date was truncated must still yield the time, not the address.
expectEqual(sessions[2].sessionID, "101", "truncated row id")
expectEqual(sessions[2].loginTime, "05:02:56", "truncated row time")
expectEqual(sessions[2].clientAddress, "10.0.0.16", "truncated row address")

expectEqual(sessions[3].type, "SSH", "ssh session type")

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


// MARK: - Write operation builders

// Command injection must be impossible: RACADM runs through a shell on the device.
expect(RACADMOperations.isSafeToken("10.0.0.1"), "plain address is safe")
expect(RACADMOperations.isSafeToken("No-Override"), "hyphenated value is safe")
expect(RACADMOperations.isSafeToken("iDRAC.Embedded.1#SystemBoardInletTemp"), "FQDD is safe")
expect(!RACADMOperations.isSafeToken("a; rm -rf /"), "semicolon rejected")
expect(!RACADMOperations.isSafeToken("a | b"), "pipe rejected")
expect(!RACADMOperations.isSafeToken("a && b"), "ampersand rejected")
expect(!RACADMOperations.isSafeToken("`whoami`"), "backtick rejected")
expect(!RACADMOperations.isSafeToken("$(id)"), "substitution rejected")
expect(!RACADMOperations.isSafeToken("a\nb"), "newline rejected")
expect(!RACADMOperations.isSafeToken("a\"b"), "double quote rejected")
expect(!RACADMOperations.isSafeToken(""), "empty rejected")

let powerOn = RACADMOperations.power(.powerUp)
expectEqual(powerOn.command, "serveraction powerup", "power on command")
expect(!powerOn.isDestructive, "power on is not destructive")

let hardReset = RACADMOperations.power(.hardReset)
expectEqual(hardReset.command, "serveraction hardreset", "hard reset command")
expect(hardReset.isDestructive, "hard reset is destructive")

let nmi = RACADMOperations.power(.nmi)
expect(nmi.isDestructive, "nmi is destructive")

// Sensor threshold writes require a writable sensor and a configuration key.
let writableSensor = RACADMSensor(
    key: "iDRAC.Embedded.1#SystemBoardInletTemp",
    name: "System Board Inlet Temp",
    type: "TEMPERATURE",
    status: "Ok",
    reading: "26C",
    lowerCritical: "-7C",
    upperCritical: "47C",
    lowerNonCritical: "3C",
    upperNonCritical: "42C",
    thresholdsWritable: true
)
let threshold = try RACADMOperations.setSensorThreshold(
    sensor: writableSensor,
    lowerNonCritical: 5,
    upperNonCritical: 40
)
expectEqual(
    threshold.command,
    "set iDRAC.Embedded.1#SystemBoardInletTemp lnc=5 unc=40",
    "threshold command"
)
expect(!threshold.isDestructive, "threshold write is not destructive")

var readOnlySensor = writableSensor
readOnlySensor.thresholdsWritable = false
do {
    _ = try RACADMOperations.setSensorThreshold(sensor: readOnlySensor, lowerNonCritical: 5, upperNonCritical: nil)
    expect(false, "read only sensor must be rejected")
} catch {
    expect(true, "read only sensor rejected")
}

var keylessSensor = writableSensor
keylessSensor.key = ""
do {
    _ = try RACADMOperations.setSensorThreshold(sensor: keylessSensor, lowerNonCritical: 5, upperNonCritical: nil)
    expect(false, "sensor without key must be rejected")
} catch {
    expect(true, "sensor without key rejected")
}

do {
    _ = try RACADMOperations.setSensorThreshold(sensor: writableSensor, lowerNonCritical: nil, upperNonCritical: nil)
    expect(false, "empty threshold change must be rejected")
} catch {
    expect(true, "empty threshold change rejected")
}

// Configuration writes reject injected values.
do {
    _ = try RACADMOperations.setConfig(object: "iDRAC.Embedded.1.NIC.1#cfgNetTuningNicSpeed", value: "1000", title: "速率")
    expect(true, "valid config accepted")
} catch {
    expect(false, "valid config must be accepted")
}
do {
    _ = try RACADMOperations.setConfig(object: "obj", value: "1; reboot", title: "注入")
    expect(false, "injected config value must be rejected")
} catch {
    expect(true, "injected config value rejected")
}

// Alert destination index range.
do {
    _ = try RACADMOperations.setAlertDestination(index: 0, value: "10.0.0.1")
    expect(false, "index 0 must be rejected")
} catch {
    expect(true, "index 0 rejected")
}
do {
    _ = try RACADMOperations.setAlertDestination(index: 17, value: "10.0.0.1")
    expect(false, "index 17 must be rejected")
} catch {
    expect(true, "index 17 rejected")
}

// Destructive operations must be marked as such.
expect(RACADMOperations.clearSEL().isDestructive, "clear SEL is destructive")
expect(RACADMOperations.clearLifecycleLog().isDestructive, "clear LC log is destructive")
expect(RACADMOperations.factoryDefaults().isDestructive, "factory defaults is destructive")
expect(RACADMOperations.resetiDRAC().isDestructive, "iDRAC reset is destructive")
expect(RACADMOperations.rollbackFirmware().isDestructive, "firmware rollback is destructive")

// Session ids must be numeric.
do {
    _ = try RACADMOperations.closeSession(id: "1; reboot")
    expect(false, "non numeric session id must be rejected")
} catch {
    expect(true, "non numeric session id rejected")
}
expectEqual(try RACADMOperations.closeSession(id: "57").command, "closessn -i 57", "close session command")

print(failures == 0 ? "ALL PASS (\(checks) checks)" : "FAILURES: \(failures)/\(checks)")
exit(failures == 0 ? 0 : 1)
