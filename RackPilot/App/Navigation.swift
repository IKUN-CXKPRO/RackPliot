// SPDX-License-Identifier: Apache-2.0
//
//  Navigation.swift
//  RackPilot
//
//  Sidebar navigation model. The item list mirrors the iDRAC7 web backend
//  feature areas tracked in docs/FEATURE-PARITY.md.
//

import SwiftUI

enum NavItem: String, CaseIterable, Identifiable, Hashable {
    case dashboard
    case system
    case hardware
    case storage
    case power
    case thermal
    case fans
    case logs
    case bios
    case network
    case users
    case sessions
    case racadm
    case alerts
    case virtualMedia
    case firmware
    case jobs
    case licenses
    case lifecycle
    case diagnostics
    case deviceConfiguration
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return "系统概览"
        case .system: return "系统信息"
        case .hardware: return "硬件清册"
        case .storage: return "存储"
        case .power: return "电源"
        case .fans: return "风扇控制"
        case .fans: return "风扇控制"
        case .thermal: return "温度与风扇"
        case .logs: return "日志"
        case .bios: return "BIOS 与启动"
        case .network: return "iDRAC 网络与服务"
        case .users: return "用户与安全"
        case .sessions: return "会话管理"
        case .racadm: return "RACADM 控制台"
        case .alerts: return "告警"
        case .virtualMedia: return "虚拟介质"
        case .firmware: return "固件"
        case .jobs: return "作业队列"
        case .licenses: return "许可证"
        case .lifecycle: return "Lifecycle Controller"
        case .deviceConfiguration: return "设备高级配置"
        case .diagnostics: return "诊断与故障排除"
        case .settings: return "设置"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.67percent"
        case .system: return "server.rack"
        case .hardware: return "cpu"
        case .storage: return "internaldrive"
        case .power: return "bolt"
        case .fans: return "fan"
        case .thermal: return "thermometer.medium"
        case .logs: return "list.bullet.rectangle"
        case .bios: return "memorychip"
        case .network: return "network"
        case .users: return "person.2.badge.key"
        case .sessions: return "person.badge.key"
        case .racadm: return "terminal"
        case .alerts: return "bell.badge"
        case .virtualMedia: return "opticaldisc"
        case .firmware: return "arrow.down.circle"
        case .jobs: return "checklist"
        case .licenses: return "key"
        case .lifecycle: return "gearshape.2"
        case .deviceConfiguration: return "switch.2"
        case .diagnostics: return "stethoscope"
        case .settings: return "slider.horizontal.3"
        }
    }

    var section: NavSection {
        switch self {
        case .dashboard: return .overview
        case .system, .hardware, .storage, .power, .thermal, .fans, .logs: return .server
        case .bios, .network, .users, .sessions, .racadm, .alerts, .virtualMedia: return .management
        case .firmware, .jobs, .licenses, .lifecycle, .diagnostics, .deviceConfiguration: return .advanced
        case .settings: return .app
        }
    }
}

enum NavSection: String, CaseIterable, Identifiable {
    case overview
    case server
    case management
    case advanced
    case app

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "概览"
        case .server: return "服务器"
        case .management: return "管理与配置"
        case .advanced: return "高级功能"
        case .app: return "应用"
        }
    }

    var items: [NavItem] {
        NavItem.allCases.filter { $0.section == self }
    }
}
