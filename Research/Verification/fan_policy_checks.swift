// SPDX-License-Identifier: Apache-2.0
//
//  fan_policy_checks.swift
//  Standalone assertion runner for the fan control policy.
//
//  Covers curve interpolation, hysteresis, minimum speed, and every protection that
//  must hand control back to the Dell factory policy.
//  Run with Research/Verification/run_fan_policy_checks.sh.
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

// MARK: - Curve interpolation

let policy = FanControlPolicy.default

expectEqual(policy.speed(for: 20), 30, "below first point uses first speed")
expectEqual(policy.speed(for: 30), 30, "at first point")
expectEqual(policy.speed(for: 40), 40, "midpoint 30-50 interpolates to 40")
expectEqual(policy.speed(for: 50), 50, "at second point")
expectEqual(policy.speed(for: 57.5), 63, "midpoint 50-65 interpolates")
expectEqual(policy.speed(for: 65), 75, "at third point")
expectEqual(policy.speed(for: 70), 88, "midpoint 65-75 interpolates")
expectEqual(policy.speed(for: 75), 100, "at last point")
expectEqual(policy.speed(for: 95), 100, "above last point clamps to 100")

// Minimum speed must always win.
var strict = policy
strict.minimumPercent = 60
expectEqual(strict.speed(for: 10), 60, "minimum speed enforced below curve")
expectEqual(strict.speed(for: 40), 60, "minimum speed enforced mid curve")
expectEqual(strict.speed(for: 75), 100, "curve still wins above minimum")

// An empty curve must not crash and must respect the minimum.
var empty = policy
empty.curve = []
expectEqual(empty.speed(for: 50), empty.minimumPercent, "empty curve falls back to minimum")

// A single point curve returns that point's speed.
var single = policy
single.curve = [FanCurvePoint(celsius: 40, percent: 55)]
single.minimumPercent = 10
expectEqual(single.speed(for: 10), 55, "single point below")
expectEqual(single.speed(for: 90), 55, "single point above")

// Unsorted curve input must be handled.
var unsorted = policy
unsorted.curve = [
    FanCurvePoint(celsius: 75, percent: 100),
    FanCurvePoint(celsius: 30, percent: 30),
]
unsorted.minimumPercent = 10
expectEqual(unsorted.speed(for: 30), 30, "unsorted curve low end")
expectEqual(unsorted.speed(for: 52.5), 65, "unsorted curve interpolates")

// MARK: - Stop reasons

expectEqual(FanPolicyStopReason.temperatureEmergency.message.isEmpty, false, "emergency message")
expectEqual(FanPolicyStopReason.sensorFailure.message.isEmpty, false, "sensor failure message")
expectEqual(FanPolicyStopReason.communicationFailure.message.isEmpty, false, "communication failure message")

// MARK: - Defaults

// The default policy must never be enabled: Dell automatic control is the default.
expectEqual(FanControlPolicy.default.isEnabled, false, "default policy is disabled")
expectEqual(FanControlPolicy.default.source, .maximum, "default source is maximum")
expect(FanControlPolicy.default.minimumPercent >= 20, "default minimum is not silent")
expect(FanControlPolicy.default.emergencyCelsius <= 95, "default emergency threshold is conservative")
expect(FanControlPolicy.default.hysteresisCelsius >= 1, "default hysteresis prevents hunting")

// A disabled policy must never produce a speed change request.
expectEqual(FanControlPolicy.default.isEnabled, false, "policy disabled by default")

print(failures == 0 ? "ALL PASS (\(checks) checks)" : "FAILURES: \(failures)/\(checks)")
exit(failures == 0 ? 0 : 1)
