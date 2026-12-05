// SPDX-License-Identifier: Apache-2.0
//
//  NetworkView.swift
//  RackPilot
//
//  iDRAC network configuration (IPv4/IPv6/DNS/VLAN), network services and ports.
//  Every write warns that the management connection may drop.
//

import SwiftUI

@MainActor
final class NetworkViewModel: FeatureViewModel {
    @Published var interfaces: [RedfishResource] = []
    @Published var networkProtocol: RedfishResource?
    @Published var hostInterfaces: [RedfishResource] = []
    @Published var serialInterfaces: [RedfishResource] = []
    @Published var edits: [String: String] = [:]
    @Published var actionMessage: String?

    func load(service: iDRACService) async {
        await perform {
            self.interfaces = try await service.managerEthernetInterfaces()
            self.networkProtocol = try await service.networkProtocol()
            self.hostInterfaces = (try? await service.members(iDRACPath.hostInterfaces)) ?? []
            self.serialInterfaces = (try? await service.members(iDRACPath.serialInterfaces)) ?? []
        }
    }

    func updateInterface(path: String, json: [String: Any], service: iDRACService) async {
        let ok = await performAction {
            try await service.updateManagerEthernet(path: path, json: json)
            try await Task.sleep(nanoseconds: 1_500_000_000)
            self.interfaces = try await service.managerEthernetInterfaces()
        }
        actionMessage = ok ? "网络配置已提交，请确认仍能访问 iDRAC。" : nil
    }

    func updateProtocol(json: [String: Any], service: iDRACService) async {
        let ok = await performAction {
            try await service.updateNetworkProtocol(json)
            try await Task.sleep(nanoseconds: 1_500_000_000)
            self.networkProtocol = try await service.networkProtocol()
        }
        actionMessage = ok ? "服务配置已更新。" : nil
    }
}

struct NetworkView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = NetworkViewModel()
    @State private var pendingWrite: PendingWrite?

    private struct PendingWrite: Identifiable {
        let id = UUID()
        var title: String
        var message: String
        var apply: () async -> Void
    }

    var body: some View {
        FeatureScaffold(
            title: "iDRAC 网络与服务",
            subtitle: "修改网络配置可能导致管理连接中断",
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: model.networkProtocol != nil || !model.interfaces.isEmpty,
            refresh: { await reload() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                if let message = model.actionMessage {
                    Label(message, systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
                interfaceSection
                servicesSection
                hostInterfacesSection
            }
        }
        .task {
            model.reloadHandler = { [weak model] in await model?.load(service: environment.service!) }
            await reload()
        }
        .sheet(item: $pendingWrite) { write in
            DestructiveConfirmation(
                title: write.title,
                message: write.message,
                confirmTitle: "仍然提交",
                onConfirm: {
                    pendingWrite = nil
                    Task { await write.apply() }
                },
                onCancel: { pendingWrite = nil }
            )
        }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }

    private var interfaceSection: some View {
        SectionCard(title: "管理网口", systemImage: "network") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.interfaces) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(item.json.string(at: "Name") ?? item.id)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            HealthBadge(state: item.health)
                        }
                        KeyValueRow(key: "MAC", value: item.json.string(at: "MACAddress"), monospaced: true)
                        KeyValueRow(key: "状态", value: item.json.string(at: "Status.State"))
                        KeyValueRow(key: "链路", value: item.json.string(at: "LinkStatus"))
                        KeyValueRow(key: "主机名", value: item.json.string(at: "HostName"))
                        KeyValueRow(key: "FQDN", value: item.json.string(at: "FQDN"))
                        KeyValueRow(key: "DHCP", value: item.json.string(at: "DHCPv4.DHCPEnabled"))
                        ForEach(item.json["IPv4Addresses"]?.arrayValue ?? [], id: \.self) { address in
                            KeyValueRow(
                                key: "IPv4",
                                value: "\(address.string(at: "Address").orDash)/\(address.string(at: "SubnetMask").orDash) · 网关 \(address.string(at: "Gateway").orDash) · \(address.string(at: "AddressOrigin").orDash)"
                            )
                        }
                        ForEach(item.json["IPv6Addresses"]?.arrayValue ?? [], id: \.self) { address in
                            KeyValueRow(key: "IPv6", value: address.string(at: "Address"), monospaced: true)
                        }
                        KeyValueRow(key: "VLAN", value: item.json.string(at: "VLAN.VLANId"))
                        KeyValueRow(key: "DNS 服务器", value: item.json["NameServers"]?.displayString)
                    }
                    .padding(.vertical, 6)
                    Divider()
                }
            }
        }
    }

    private var servicesSection: some View {
        SectionCard(title: "网络服务与端口", systemImage: "gearshape.2") {
            if let proto = model.networkProtocol {
                VStack(alignment: .leading, spacing: 0) {
                    KeyValueRow(key: "主机名", value: proto.json.string(at: "HostName"))
                    KeyValueRow(key: "FQDN", value: proto.json.string(at: "FQDN"))
                    serviceRow("HTTP", proto.json["HTTP"])
                    serviceRow("HTTPS", proto.json["HTTPS"])
                    serviceRow("SSH", proto.json["SSH"])
                    serviceRow("Telnet", proto.json["Telnet"])
                    serviceRow("SNMP", proto.json["SNMP"])
                    serviceRow("IPMI over LAN", proto.json["IPMI"])
                    serviceRow("KVMIP", proto.json["KVMIP"])
                    KeyValueRow(key: "NTP", value: proto.json["NTP"]?.displayString)
                }
            } else {
                Text("没有 NetworkProtocol 数据。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func serviceRow(_ name: String, _ value: JSONValue?) -> some View {
        KeyValueRow(
            key: name,
            value: "\(value?.bool(at: "ProtocolEnabled") == true ? "启用" : "禁用") · 端口 \(value?.string(at: "Port").orDash)"
        )
    }

    private var hostInterfacesSection: some View {
        SectionCard(title: "主机接口与串口", systemImage: "cable.connector") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.hostInterfaces + model.serialInterfaces) { item in
                    KeyValueRow(key: item.json.string(at: "Name") ?? item.id, value: item.json.string(at: "Description"))
                    Divider()
                }
                if model.hostInterfaces.isEmpty, model.serialInterfaces.isEmpty {
                    Text("设备未返回主机接口信息。")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
