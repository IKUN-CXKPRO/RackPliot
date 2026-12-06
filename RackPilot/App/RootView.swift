// SPDX-License-Identifier: Apache-2.0
//
//  RootView.swift
//  RackPilot
//
//  Main window: sidebar + detail. When no session is active the connection page
//  replaces the detail area so the app never shows stale or fabricated data.
//

import SwiftUI

struct RootView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.openWindow) private var openWindow
    @State private var selection: NavItem? = .dashboard
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
        } detail: {
            detail
        }
        .navigationTitle(environment.serverSummary?.model ?? "RackPilot")
        .toolbar { toolbarContent }
        .sheet(isPresented: certificateSheetBinding) {
            if case let .awaitingCertificateApproval(fingerprint) = environment.state {
                CertificateApprovalSheet(fingerprint: fingerprint)
                    .environmentObject(environment)
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $selection) {
            if let summary = environment.serverSummary {
                Section {
                    ServerSummaryRow(summary: summary)
                }
            }
            ForEach(NavSection.allCases) { section in
                Section(section.title) {
                    ForEach(section.items) { item in
                        Label(item.title, systemImage: item.icon)
                            .tag(item)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        .safeAreaInset(edge: .bottom) {
            ConnectionStatusBar()
                .environmentObject(environment)
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if environment.isConnected {
            switch selection ?? .dashboard {
            case .dashboard: DashboardView()
            case .system: SystemInfoView()
            case .hardware: HardwareView()
            case .storage: StorageView()
            case .power: PowerView()
            case .thermal: ThermalView()
            case .fans: FanControlView()
            case .logs: LogsView()
            case .bios: BiosView()
            case .network: NetworkView()
            case .users: UsersView()
            case .sessions: SessionsView()
            case .racadm: RACADMConsoleView()
            case .alerts: AlertsView()
            case .virtualMedia: VirtualMediaView()
            case .firmware: FirmwareView()
            case .jobs: JobsView()
            case .licenses: LicensesView()
            case .lifecycle: LifecycleView()
            case .diagnostics: DiagnosticsView()
            case .deviceConfiguration: DeviceConfigurationView()
            case .settings: AppSettingsView()
            }
        } else {
            ConnectionView()
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                Task { await environment.refreshSummary() }
            } label: {
                Label("刷新摘要", systemImage: "arrow.clockwise")
            }
            .disabled(!environment.isConnected)
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                openConsoleWindow()
            } label: {
                Label("虚拟控制台", systemImage: "display")
            }
            .disabled(!environment.isConnected)
        }
    }

    private var certificateSheetBinding: Binding<Bool> {
        Binding(
            get: {
                if case .awaitingCertificateApproval = environment.state { return true }
                return false
            },
            set: { value in
                if !value { environment.cancelCertificateApproval() }
            }
        )
    }

    private func openConsoleWindow() {
        openWindow(id: "console")
    }
}

struct ServerSummaryRow: View {
    var summary: ServerSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(summary.model)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                HealthBadge(state: summary.health)
            }
            Text("服务标签 \(summary.serviceTag) · \(summary.powerState)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("iDRAC \(summary.iDRACVersion) · BIOS \(summary.biosVersion)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

struct ConnectionStatusBar: View {
    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(environment.isConnected ? Color.green : Color.secondary)
                .frame(width: 8, height: 8)
            Text(statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if environment.isConnected {
                Button("断开") {
                    Task { await environment.disconnect() }
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var statusText: String {
        switch environment.state {
        case .disconnected: return "未连接"
        case .connecting: return "正在连接…"
        case .awaitingCertificateApproval: return "等待确认证书"
        case .connected: return environment.selectedProfile?.displayName ?? "已连接"
        case let .failed(message): return message
        }
    }
}

/// Sheet shown the first time a self-signed iDRAC certificate is seen.
struct CertificateApprovalSheet: View {
    @EnvironmentObject private var environment: AppEnvironment
    var fingerprint: CertificateFingerprint

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("确认服务器证书", systemImage: "lock.shield")
                .font(.headline)
            Text("该 iDRAC 使用自签名证书。请确认以下 SHA-256 指纹与设备一致后再信任。")
                .fixedSize(horizontal: false, vertical: true)
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    KeyValueRow(key: "主机", value: environment.selectedProfile?.host)
                    KeyValueRow(key: "主题", value: fingerprint.subjectSummary)
                    KeyValueRow(key: "有效期至", value: fingerprint.notAfter.map { Format.date($0) })
                    VStack(alignment: .leading, spacing: 4) {
                        Text("SHA-256 指纹")
                            .foregroundStyle(.secondary)
                        Text(fingerprint.shortDescription)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                .padding(6)
            }
            if fingerprint.isExpired {
                Label("该证书已过期。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("取消") { environment.cancelCertificateApproval() }
                Button("信任并继续") {
                    if let host = environment.selectedProfile?.host {
                        environment.trustCertificate(fingerprint, host: host)
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
