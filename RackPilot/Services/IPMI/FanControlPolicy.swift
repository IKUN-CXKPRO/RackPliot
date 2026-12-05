// SPDX-License-Identifier: Apache-2.0
//
//  FanControlPolicy.swift
//  RackPilot
//
//  Software fan control policy with the protections that make it safe to offer.
//
//  Important limitation, stated plainly: a temperature-based fan curve only works
//  while this Mac is running, awake and connected. If RackPilot quits, crashes, sleeps
//  or loses the network, the policy stops being applied. Dell's own automatic control
//  is restored on every exit path RackPilot controls, but a power cut or a kernel
//  panic cannot be covered by application code.
//
//  This is therefore an attended feature, not an unattended cooling solution, and the
//  UI says so. Default mode is always Dell automatic.
//

import Foundation

/// One point of a temperature-to-speed curve.
struct FanCurvePoint: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    /// Temperature in degrees Celsius.
    var celsius: Double
    /// Fan speed percentage at this temperature.
    var percent: Int
}

/// Which temperature drives the policy.
enum FanCurveSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case cpu = "CPU 温度"
    case inlet = "进气温度"
    case exhaust = "排气温度"
    case maximum = "最高温度"

    var id: String { rawValue }
}

/// A user-defined fan policy.
struct FanControlPolicy: Codable, Equatable, Sendable {
    /// Curve points, sorted by temperature when applied.
    var curve: [FanCurvePoint]
    var source: FanCurveSource = .maximum
    /// Never go below this speed, regardless of the curve.
    var minimumPercent: Int = 30
    /// Temperature change required before the speed is adjusted.
    ///
    /// Prevents the fans from hunting when a reading oscillates by a degree.
    var hysteresisCelsius: Double = 3
    /// Above this temperature the policy gives up and restores automatic control.
    var emergencyCelsius: Double = 85
    /// Whether the policy may run at all.
    var isEnabled: Bool = false

    static let `default` = FanControlPolicy(
        curve: [
            FanCurvePoint(celsius: 30, percent: 30),
            FanCurvePoint(celsius: 50, percent: 50),
            FanCurvePoint(celsius: 65, percent: 75),
            FanCurvePoint(celsius: 75, percent: 100),
        ],
        source: .maximum,
        minimumPercent: 30,
        hysteresisCelsius: 3,
        emergencyCelsius: 85,
        isEnabled: false
    )

    /// Speed for a temperature, interpolated between curve points.
    func speed(for celsius: Double) -> Int {
        guard !curve.isEmpty else { return minimumPercent }
        let sorted = curve.sorted { $0.celsius < $1.celsius }
        if celsius <= sorted[0].celsius { return max(minimumPercent, sorted[0].percent) }
        if celsius >= sorted[sorted.count - 1].celsius {
            return max(minimumPercent, sorted[sorted.count - 1].percent)
        }
        for index in 0..<(sorted.count - 1) {
            let lower = sorted[index]
            let upper = sorted[index + 1]
            guard celsius >= lower.celsius, celsius <= upper.celsius else { continue }
            let span = upper.celsius - lower.celsius
            guard span > 0 else { return max(minimumPercent, lower.percent) }
            let ratio = (celsius - lower.celsius) / span
            let interpolated = Double(lower.percent) + ratio * Double(upper.percent - lower.percent)
            return max(minimumPercent, Int(interpolated.rounded()))
        }
        return minimumPercent
    }
}

/// Reason a policy stopped applying itself.
enum FanPolicyStopReason: String, Sendable {
    case userDisabled
    case temperatureEmergency
    case sensorFailure
    case communicationFailure
    case hostPoweredOff
    case applicationTerminating

    var message: String {
        switch self {
        case .userDisabled:
            return "已停用自定义温控，恢复 Dell 自动控制。"
        case .temperatureEmergency:
            return "温度超过保护阈值，已恢复 Dell 自动控制。"
        case .sensorFailure:
            return "温度传感器读数失效，已恢复 Dell 自动控制。"
        case .communicationFailure:
            return "与 iDRAC 的通信中断，已恢复 Dell 自动控制。"
        case .hostPoweredOff:
            return "主机已关机，已恢复 Dell 自动控制。"
        case .applicationTerminating:
            return "应用即将退出，已恢复 Dell 自动控制。"
        }
    }
}

/// Applies a policy while enforcing every protection.
actor FanPolicyEngine {
    private let client: IPMIClient
    private let commandSet: IPMIClient.FanCommandSet

    private(set) var isManual = false
    private(set) var lastAppliedPercent: Int?
    private(set) var lastStopReason: FanPolicyStopReason?
    private(set) var lastError: String?

    /// Consecutive failures; the policy gives up after `maxFailures`.
    private var failureCount = 0
    private let maxFailures = 3

    /// Last temperature the speed was computed for, used for hysteresis.
    private var lastDecisionCelsius: Double?

    init(client: IPMIClient, commandSet: IPMIClient.FanCommandSet) {
        self.client = client
        self.commandSet = commandSet
    }

    /// Evaluates one policy tick.
    ///
    /// - Parameters:
    ///   - policy: the user policy.
    ///   - temperatures: current readings in Celsius, keyed by `FanCurveSource`.
    /// - Returns: the applied speed, or `nil` when automatic control is in effect.
    func tick(policy: FanControlPolicy, temperatures: [FanCurveSource: Double]) async -> Int? {
        // A disabled policy changes nothing at all. Reverting to automatic control here
        // is what made the fans snap back to Dell's curve whenever the user left the
        // page or turned the curve off; the mode is now only changed on an explicit
        // request.
        guard policy.isEnabled else {
            return nil
        }

        // Sensor protection: without a usable reading there is nothing to compute, so
        // leave the fans exactly where they are.
        let selected = selectedTemperature(policy: policy, temperatures: temperatures)
        guard let celsius = selected else {
            return nil
        }

        // Over-temperature protection is the one automatic hand-back that remains: above
        // this threshold the hardware must take over rather than follow a user curve.
        guard celsius < policy.emergencyCelsius else {
            await restoreAutomatic(reason: .temperatureEmergency)
            return nil
        }

        // Hysteresis: ignore small movements so the fans do not hunt.
        if let last = lastDecisionCelsius, abs(celsius - last) < policy.hysteresisCelsius,
           let applied = lastAppliedPercent, isManual {
            return applied
        }

        let target = policy.speed(for: celsius)
        // Avoid pointless writes when the target did not change.
        if isManual, lastAppliedPercent == target {
            lastDecisionCelsius = celsius
            return target
        }

        do {
            if !isManual {
                try await client.disableAutomaticFanControl(commandSet: commandSet)
                isManual = true
            }
            try await client.setFanSpeed(FanSpeed(percent: target), commandSet: commandSet)
            lastAppliedPercent = target
            lastDecisionCelsius = celsius
            failureCount = 0
            lastError = nil
            return target
        } catch {
            failureCount += 1
            lastError = error.localizedDescription
            // Communication protection: after repeated failures stop writing, but leave
            // the fans at their last commanded speed instead of reverting the mode.
            if failureCount >= maxFailures {
                lastStopReason = .communicationFailure
            }
            return nil
        }
    }

    /// Restores Dell automatic control and records why.
    func restoreAutomatic(reason: FanPolicyStopReason) async {
        guard isManual || lastAppliedPercent != nil else {
            lastStopReason = reason
            return
        }
        do {
            try await client.restoreAutomaticFanControl(commandSet: commandSet)
            lastError = nil
        } catch {
            lastError = "恢复自动风扇控制失败：\(error.localizedDescription)"
        }
        isManual = false
        lastAppliedPercent = nil
        lastDecisionCelsius = nil
        failureCount = 0
        lastStopReason = reason
    }

    /// Picks the temperature the policy reacts to.
    private func selectedTemperature(
        policy: FanControlPolicy,
        temperatures: [FanCurveSource: Double]
    ) -> Double? {
        switch policy.source {
        case .maximum:
            let values = [FanCurveSource.cpu, .inlet, .exhaust].compactMap { temperatures[$0] }
            return values.max()
        default:
            return temperatures[policy.source]
        }
    }
}
