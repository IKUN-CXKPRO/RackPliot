// SPDX-License-Identifier: Apache-2.0
//
//  ipmi_checks.swift
//  Standalone assertion runner for the IPMI layer.
//
//  Fixtures are verbatim `ipmitool sdr elist` output captured from a Dell PowerEdge
//  R720xd (Board Product: PowerEdge R720) with iDRAC7 2.65.65.65, identifiers removed.
//  Run with Research/Verification/run_ipmi_checks.sh.
//

import Foundation

var failures = 0, checks = 0
func expect(_ c: Bool, _ l: String) { checks += 1; if c { print("PASS  \(l)") } else { failures += 1; print("FAIL  \(l)") } }
func expectEqual<T: Equatable>(_ a: T, _ b: T, _ l: String) { checks += 1; if a == b { print("PASS  \(l)") } else { failures += 1; print("FAIL  \(l): \(a) != \(b)") } }

// Real output captured from R720xd / iDRAC7 2.65.65.65
let sdr = """
SEL              | 72h | ns  |  7.1 | No Reading
Intrusion        | 73h | ok  |  7.1 | 
Fan1             | 30h | ns  |  7.1 | No Reading
Fan2             | 31h | ns  |  7.1 | No Reading
Fan3             | 32h | ns  |  7.1 | No Reading
Fan4             | 33h | ok  |  7.1 | 7080 RPM
Fan5             | 34h | ns  |  7.1 | No Reading
Fan6             | 35h | ns  |  7.1 | No Reading
Fan Redundancy   | 75h | ns  |  7.1 | No Reading
Inlet Temp       | 04h | ok  |  7.1 | 26 degrees C
Exhaust Temp     | 01h | ok  |  7.1 | 32 degrees C
Temp             | 0Eh | ns  |  3.1 | No Reading
"""
let sensors = IPMIClient.parseSensors(sdr)
expectEqual(sensors.count, 12, "sensor count")

let fan4 = sensors.first { $0.name == "Fan4" }
expectEqual(fan4?.sensorID, "33h", "fan4 id")
expectEqual(fan4?.status, "ok", "fan4 status")
expectEqual(fan4?.reading, "7080 RPM", "fan4 reading")
expectEqual(fan4?.value, 7080.0, "fan4 rpm value")
expectEqual(fan4?.unit, "RPM", "fan4 unit")
expect(fan4?.isAvailable == true, "fan4 available")

let fan1 = sensors.first { $0.name == "Fan1" }
expectEqual(fan1?.status, "ns", "fan1 status")
expect(fan1?.isAvailable == false, "fan1 unavailable")
expectEqual(fan1?.value, nil, "fan1 no value")

let inlet = sensors.first { $0.name == "Inlet Temp" }
expectEqual(inlet?.value, 26.0, "inlet temperature")
expectEqual(inlet?.unit, "degrees C", "inlet unit")

// Empty reading must not be treated as available.
let intrusion = sensors.first { $0.name == "Intrusion" }
expect(intrusion != nil, "intrusion parsed")
expectEqual(intrusion?.reading, "", "intrusion empty reading")

// Platform detection: R720/R720xd are 11G (0x30 0x30), R730 is 12G (0x30 0xce).
expect(IPMIClient.fanCommandSet(forProduct: "PowerEdge R720") == .eleventhGeneration, "R720 is 11G")
expect(IPMIClient.fanCommandSet(forProduct: "PowerEdge R720xd") == .eleventhGeneration, "R720xd is 11G")
expect(IPMIClient.fanCommandSet(forProduct: "PowerEdge R620") == .eleventhGeneration, "R620 is 11G")
expect(IPMIClient.fanCommandSet(forProduct: "PowerEdge R730") == .twelfthGeneration, "R730 is 12G")
expect(IPMIClient.fanCommandSet(forProduct: "PowerEdge R630") == .twelfthGeneration, "R630 is 12G")

let eleventh = IPMIClient.FanCommandSet.eleventhGeneration
expectEqual(eleventh.disableAutomatic, ["0x30","0x30","0x01","0x00"], "11G disable auto")
expectEqual(eleventh.enableAutomatic, ["0x30","0x30","0x01","0x01"], "11G enable auto")
expectEqual(eleventh.setSpeed(FanSpeed(percent: 50)), ["0x30","0x30","0x02","0xff","0x32"], "11G 50% speed")
expectEqual(eleventh.setSpeed(FanSpeed(percent: 100)), ["0x30","0x30","0x02","0xff","0x64"], "11G 100% speed")
expectEqual(eleventh.setSpeed(FanSpeed(percent: 0)), ["0x30","0x30","0x02","0xff","0x00"], "11G 0% speed")

let twelfth = IPMIClient.FanCommandSet.twelfthGeneration
expectEqual(twelfth.setSpeed(FanSpeed(percent: 30)), ["0x30","0xce","0x02","0xff","0x1e"], "12G 30% speed")

// Out-of-range speeds must clamp, never produce an invalid byte.
expectEqual(FanSpeed(percent: 150).clamped, 100, "clamp high")
expectEqual(FanSpeed(percent: -20).clamped, 0, "clamp low")
expectEqual(FanSpeed(percent: 255).hexByte, "64", "clamped hex byte")

print(failures == 0 ? "ALL PASS (\(checks) checks)" : "FAILURES: \(failures)/\(checks)")
exit(failures == 0 ? 0 : 1)
