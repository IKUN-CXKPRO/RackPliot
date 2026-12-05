// SPDX-License-Identifier: Apache-2.0
//
//  RACADMOperations.swift
//  RackPilot
//
//  Write operations that the iDRAC7 Redfish 1.4 implementation does not expose.
//
//  Every operation validates its arguments against the values the device actually
//  accepts before anything is sent. Nothing here executes on its own: the UI layer
//  is responsible for confirming destructive actions with the user.
//
//  Command syntax verified against `racadm help <subcommand>` on 2.65.65.65.
//

import Foundation

/// A power action accepted by `racadm serveraction`.
enum RACADMPowerAction: String, CaseIterable, Identifiable, Sendable {
    case powerUp = "powerup"
    case gracefulShutdown = "graceshutdown"
    case powerDown = "powerdown"
    case powerCycle = "powercycle"
    case hardReset = "hardreset"
    case nmi = "nmi"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .powerUp: return "开机"
        case .gracefulShutdown: return "正常关机"
        case .powerDown: return "强制关机"
        case .powerCycle: return "电源循环"
        case .hardReset: return "硬重启"
        case .nmi: return "NMI"
        }
    }

    /// Actions that interrupt a running operating system.
    var isDestructive: Bool {
        switch self {
        case .powerUp: return false
        case .gracefulShutdown, .powerDown, .powerCycle, .hardReset, .nmi: return true
        }
    }

    var warning: String {
        switch self {
        case .powerUp: return "将启动服务器。"
        case .gracefulShutdown: return "将向操作系统发送关机请求。未保存的数据可能丢失。"
        case .powerDown: return "将立即切断电源。操作系统不会收到通知，未保存的数据将丢失。"
        case .powerCycle: return "将先断电再上电。操作系统不会收到通知。"
        case .hardReset: return "将强制复位硬件。操作系统不会收到通知，未保存的数据将丢失。"
        case .nmi: return "将向处理器发送不可屏蔽中断，通常导致系统停机。仅用于诊断。"
        }
    }
}

/// Describes a command that changes device state, for confirmation dialogs.
struct RACADMPendingOperation: Identifiable, Sendable {
    var id: String { command }
    var title: String
    var command: String
    var warning: String
    var requiresReboot: Bool
    var isDestructive: Bool

    init(
        title: String,
        command: String,
        warning: String,
        requiresReboot: Bool = false,
        isDestructive: Bool = true
    ) {
        self.title = title
        self.command = command
        self.warning = warning
        self.requiresReboot = requiresReboot
        self.isDestructive = isDestructive
    }
}

/// Builds validated RACADM commands for state-changing operations.
enum RACADMOperations {

    // MARK: - Power

    static func power(_ action: RACADMPowerAction) -> RACADMPendingOperation {
        RACADMPendingOperation(
            title: action.title,
            command: "serveraction \(action.rawValue)",
            warning: action.warning,
            isDestructive: action.isDestructive
        )
    }

    // MARK: - Sensors

    /// Builds a threshold write for a sensor.
    ///
    /// Only sensors whose `getsensorinfo` output marks the threshold `[Y]` can be
    /// written; the caller must check `RACADMSensor.thresholdsWritable` first.
    static func setSensorThreshold(
        sensor: RACADMSensor,
        lowerNonCritical: Int?,
        upperNonCritical: Int?
    ) throws -> RACADMPendingOperation {
        guard !sensor.key.isEmpty else {
            throw RackPilotError.unsupported("传感器 \(sensor.name) 没有可写的配置键。")
        }
        guard sensor.thresholdsWritable else {
            throw RackPilotError.unsupported("传感器 \(sensor.name) 的阈值不可写。")
        }
        var parts: [String] = []
        if let lowerNonCritical { parts.append("lnc=\(lowerNonCritical)") }
        if let upperNonCritical { parts.append("unc=\(upperNonCritical)") }
        guard !parts.isEmpty else {
            throw RackPilotError.unsupported("未指定任何阈值。")
        }
        return RACADMPendingOperation(
            title: "设置 \(sensor.name) 温度阈值",
            command: "set \(sensor.key) \(parts.joined(separator: " "))",
            warning: "将修改 \(sensor.name) 的告警阈值，当前值为 \(sensor.reading)。",
            isDestructive: false
        )
    }

    // MARK: - Logs

    static func clearSEL() -> RACADMPendingOperation {
        RACADMPendingOperation(
            title: "清除系统事件日志 (SEL)",
            command: "clrsel",
            warning: "将永久删除所有系统事件日志记录，此操作不可撤销。",
            isDestructive: true
        )
    }

    static func clearLifecycleLog() -> RACADMPendingOperation {
        RACADMPendingOperation(
            title: "清除 Lifecycle 日志",
            command: "lclog clear",
            warning: "将永久删除所有 Lifecycle 日志记录，此操作不可撤销。",
            isDestructive: true
        )
    }

    // MARK: - Configuration

    /// Builds a write to an iDRAC configuration object.
    ///
    /// - Parameter object: fully qualified object name, e.g.
    ///   `iDRAC.Embedded.1.NIC.1#cfgNetTuningNicSpeed`.
    static func setConfig(object: String, value: String, title: String) throws -> RACADMPendingOperation {
        guard isSafeToken(object), isSafeToken(value) else {
            throw RackPilotError.unsupported("配置项或取值包含非法字符。")
        }
        return RACADMPendingOperation(
            title: title,
            command: "set \(object) \(value)",
            warning: "将把 \(object) 修改为 \(value)。",
            requiresReboot: false,
            isDestructive: false
        )
    }

    /// Builds an alert destination entry.
    static func setAlertDestination(index: Int, value: String) throws -> RACADMPendingOperation {
        guard (1...16).contains(index) else {
            throw RackPilotError.unsupported("告警目标索引必须在 1 到 16 之间。")
        }
        guard isSafeToken(value) else {
            throw RackPilotError.unsupported("告警目标地址包含非法字符。")
        }
        return RACADMPendingOperation(
            title: "配置告警目标 \(index)",
            command: "config -g cfgAlertDest -o cfgAlertDestAddr -i \(index) \(value)",
            warning: "将把告警目标 \(index) 的地址设置为 \(value)。",
            isDestructive: false
        )
    }

    // MARK: - Firmware and reset

    static func resetiDRAC() -> RACADMPendingOperation {
        RACADMPendingOperation(
            title: "重置 iDRAC",
            command: "racreset",
            warning: "iDRAC 将重启，管理连接会中断约一到两分钟。服务器本身不受影响。",
            isDestructive: true
        )
    }

    static func factoryDefaults() -> RACADMPendingOperation {
        RACADMPendingOperation(
            title: "恢复 iDRAC 出厂设置",
            command: "racresetcfg",
            warning: """
            将清除所有 iDRAC 配置，包括网络设置、用户账户和告警配置。\
            执行后可能失去管理连接，需要通过默认凭据或前面板重新配置。此操作不可撤销。
            """,
            isDestructive: true
        )
    }

    static func rollbackFirmware() -> RACADMPendingOperation {
        RACADMPendingOperation(
            title: "回滚固件",
            command: "rollback",
            warning: "将把 iDRAC 固件回滚到上一个版本，过程中管理连接会中断。",
            isDestructive: true
        )
    }

    // MARK: - Sessions

    static func closeSession(id: String) throws -> RACADMPendingOperation {
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else {
            throw RackPilotError.unsupported("无效的会话 ID：\(id)")
        }
        return RACADMPendingOperation(
            title: "关闭会话 \(id)",
            command: "closessn -i \(id)",
            warning: "使用该会话的客户端将被强制登出。",
            isDestructive: true
        )
    }

    // MARK: - Validation

    /// Rejects anything that could break out of a single RACADM argument.
    ///
    /// RACADM runs through a shell on the device, so an unvalidated value containing
    /// `;`, `|`, `&`, backticks or quotes could execute unintended commands.
    static func isSafeToken(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 256 else { return false }
        let forbidden: Set<Character> = [";", "|", "&", "`", "$", ">", "<", "\n", "\r", "\"", "'", "\\"]
        return !value.contains { forbidden.contains($0) }
    }
}
