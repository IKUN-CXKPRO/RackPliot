// SPDX-License-Identifier: Apache-2.0
//
//  DiagnosticsView.swift
//  RackPilot
//
//  Troubleshooting overview built from real device data: health rollup, critical
//  events, sensor anomalies and the list of diagnostics features this firmware
//  does not expose.
//

import SwiftUI

@MainActor
final class DiagnosticsViewModel: FeatureViewModel {
    @Published var system: RedfishResource?
    @Published var chassis: RedfishResource?
    @Published var manager: RedfishResource?
    @Published var temperatures: [RedfishResource] = []
    @Published var fans: [RedfishResource] = []
    @Published var voltages: [RedfishResource] = []
    @Published var criticalEvents: [LogEntry] = []
    @Published var redfishRoot: RedfishResource?

    func load(service: iDRACService) async {
        await perform {
            self.system = try await service.system()
            self.chassis = try? await service.chassis()
            self.manager = try? await service.manager()
            self.temperatures = (try? await service.temperatures()) ?? []
            self.fans = (try? await service.fans()) ?? []
            self.voltages = (try? await service.voltages()) ?? []
            self.redfishRoot = try? await service.resource(iDRACPath.root)
            let entries = (try? await service.logEntries(entriesPath: iDRACPath.selEntries, limit: 800)) ?? []
            self.criticalEvents = entries
                .filter { entry in
                    let severity = entry.severity?.lowercased() ?? ""
                    return severity.contains("critical") || severity.contains("assert") || severity.contains("error")
                }
                .sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
                .prefix(30)
                .map { $0 }
        }
    }

    var anomalies: [RedfishResource] {
        (temperatures + fans + voltages).filter { $0.health == .critical || $0.health == .warning }
    }

    var capabilities: [(String, String)] {
        guard let root = redfishRoot?.json.objectValue else { return [] }
        return root.keys.sorted().map { ($0, "可用") }
    }
}

struct DiagnosticsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = DiagnosticsViewModel()

    var body: some View {
        FeatureScaffold(
            title: "诊断与故障排除",
            subtitle: "基于设备实时数据的健康检查",
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: model.system != nil,
            refresh: { await reload() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                healthSection
                anomaliesSection
                eventsSection
                capabilitiesSection
                unavailableSection
            }
        }
        .task { await reload() }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }

    private var healthSection: some View {
        SectionCard(title: "健康汇总", systemImage: "heart.text.square") {
            VStack(alignment: .leading, spacing: 0) {
                KeyValueRow(key: "系统", value: model.system?.healthRollup.label)
                KeyValueRow(key: "机箱", value: model.chassis?.healthRollup.label)
                KeyValueRow(key: "iDRAC", value: model.manager?.health.label)
                KeyValueRow(key: "Redfish 版本", value: model.redfishRoot?.json.string(at: "RedfishVersion"))
                KeyValueRow(key: "iDRAC 时间", value: model.manager?.json.string(at: "DateTime"))
            }
        }
    }

    private var anomaliesSection: some View {
        SectionCard(title: "异常传感器（\(model.anomalies.count)）", systemImage: "exclamationmark.triangle") {
            if model.anomalies.isEmpty {
                Text("未发现处于警告或严重状态的传感器。")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.anomalies) { sensor in
                        HStack {
                            Text(sensor.json.string(at: "Name") ?? sensor.id)
                            Spacer()
                            Text(sensor.json.string(at: "Reading") ?? sensor.json.string(at: "ReadingCelsius") ?? "—")
                            HealthBadge(state: sensor.health)
                        }
                        .padding(.vertical, 4)
                        Divider()
                    }
                }
            }
        }
    }

    private var eventsSection: some View {
        SectionCard(title: "严重事件（\(model.criticalEvents.count)）", systemImage: "list.bullet.rectangle") {
            if model.criticalEvents.isEmpty {
                Text("最近没有严重级别的事件。")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.criticalEvents) { entry in
                        HStack(alignment: .top) {
                            Text(Format.rawDate(entry.createdRaw))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 150, alignment: .leading)
                            Text(entry.message)
                            Spacer()
                        }
                        Divider()
                    }
                }
            }
        }
    }

    private var capabilitiesSection: some View {
        SectionCard(title: "服务根能力", systemImage: "checklist") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.capabilities, id: \.0) { item in
                    KeyValueRow(key: item.0, value: item.1)
                    Divider()
                }
            }
        }
    }

    private var unavailableSection: some View {
        SectionCard(title: "当前固件未提供的诊断能力", systemImage: "xmark.circle") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach([
                    "SupportAssist / 技术支持报告（Redfish 无对应服务）",
                    "系统崩溃信息导出（需 RACADM 或 WS-Man）",
                    "vFlash 管理（Redfish 未暴露 vFlash 资源）",
                    "机箱入侵传感器（当前传感器集合未包含）",
                    "诊断服务 DCIM_DiagnosticsService（WS-Man 类不存在）",
                ], id: \.self) { item in
                    Label(item, systemImage: "minus.circle")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
