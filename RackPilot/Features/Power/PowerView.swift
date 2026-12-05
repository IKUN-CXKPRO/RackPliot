// SPDX-License-Identifier: Apache-2.0
//
//  PowerView.swift
//  RackPilot
//
//  Power readings, redundancy, PSU inventory, live consumption history and the
//  full set of Redfish power actions (each gated by an explicit confirmation).
//

import SwiftUI
import Charts

struct PowerSample: Identifiable {
    let id = UUID()
    let date: Date
    let watts: Double
}

@MainActor
final class PowerViewModel: FeatureViewModel {
    @Published var power: RedfishResource?
    @Published var supplies: [RedfishResource] = []
    @Published var system: RedfishResource?
    @Published var samples: [PowerSample] = []
    @Published var actionMessage: String?
    @Published var isPolling = false

    func load(service: iDRACService) async {
        await perform {
            self.power = try await service.power()
            self.supplies = (try? await service.powerSupplies()) ?? []
            self.system = try? await service.system()
            if let watts = self.currentWatts {
                self.samples.append(PowerSample(date: Date(), watts: watts))
                self.samples = Array(self.samples.suffix(120))
            }
        }
    }

    var powerControl: JSONValue? { power?.json["PowerControl"]?.arrayValue?.first }
    var currentWatts: Double? { powerControl?.double(at: "PowerConsumedWatts") }
    var averageWatts: Double? { powerControl?.double(at: "PowerMetrics.AverageConsumedWatts") }
    var peakWatts: Double? { powerControl?.double(at: "PowerMetrics.MaxConsumedWatts") }
    var minWatts: Double? { powerControl?.double(at: "PowerMetrics.MinConsumedWatts") }
    var capWatts: Double? { powerControl?.double(at: "PowerLimit.LimitInWatts") }
    var capEnabled: Bool? { powerControl?.bool(at: "PowerLimit.LimitException") }
    var energykWh: Double? { powerControl?.double(at: "PowerMetrics.EnergykWh") }
    var redundancy: [JSONValue] { power?.json["Redundancy"]?.arrayValue ?? [] }

    func reset(_ type: String, service: iDRACService) async {
        let ok = await performAction {
            try await service.resetSystem(type)
            try await Task.sleep(nanoseconds: 2_000_000_000)
            self.system = try await service.system()
        }
        actionMessage = ok ? "已提交电源操作：\(type)。" : nil
    }

    /// Polls power consumption to build the history chart.
    func startPolling(service: iDRACService) async {
        guard !isPolling else { return }
        isPolling = true
        while isPolling {
            if let resource = try? await service.power(), let watts = resource.json["PowerControl"]?
                .arrayValue?.first?.double(at: "PowerConsumedWatts") {
                samples.append(PowerSample(date: Date(), watts: watts))
                samples = Array(samples.suffix(240))
                power = resource
            }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
    }

    func stopPolling() { isPolling = false }
}

struct PowerView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = PowerViewModel()
    @State private var pendingReset: String?

    private let resetTypes: [(String, String, Bool)] = [
        ("On", "开机", false),
        ("GracefulShutdown", "正常关机", true),
        ("ForceOff", "强制关机", true),
        ("ForceRestart", "热重启", true),
        ("PushPowerButton", "按电源键", true),
        ("Nmi", "发送 NMI", true),
    ]

    var body: some View {
        FeatureScaffold(
            title: "电源",
            subtitle: model.system?.json.string(at: "PowerState"),
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: model.power != nil,
            refresh: { await reload() },
            toolbar: AnyView(
                Toggle(model.isPolling ? "停止实时采样" : "实时采样（5 秒）", isOn: Binding(
                    get: { model.isPolling },
                    set: { enabled in
                        if enabled {
                            Task { await model.startPolling(service: environment.service!) }
                        } else {
                            model.stopPolling()
                        }
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
            )
        ) {
            VStack(alignment: .leading, spacing: 16) {
                if let message = model.actionMessage {
                    Label(message, systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
                tiles
                historyChart
                actionsSection
                suppliesSection
                redundancySection
                rawSection
            }
        }
        .task {
            model.reloadHandler = { [weak model] in await model?.load(service: environment.service!) }
            await reload()
        }
        .onDisappear { model.stopPolling() }
        .sheet(item: Binding(get: { pendingReset.map { ResetRequest(type: $0) } }, set: { pendingReset = $0?.type })) { request in
            DestructiveConfirmation(
                title: "确认电源操作",
                message: "即将执行 \(request.type)。该操作可能立即中断服务器运行。",
                confirmTitle: "执行 \(request.type)",
                onConfirm: {
                    pendingReset = nil
                    Task { await model.reset(request.type, service: environment.service!) }
                },
                onCancel: { pendingReset = nil }
            )
        }
    }

    private struct ResetRequest: Identifiable {
        var type: String
        var id: String { type }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }

    private var tiles: some View {
        MetricGrid(tiles: [
            MetricTile(title: "当前功耗", value: Format.watts(model.currentWatts), systemImage: "bolt"),
            MetricTile(title: "平均功耗", value: Format.watts(model.averageWatts), systemImage: "chart.bar"),
            MetricTile(title: "峰值功耗", value: Format.watts(model.peakWatts), systemImage: "arrow.up.right"),
            MetricTile(title: "最低功耗", value: Format.watts(model.minWatts), systemImage: "arrow.down.right"),
            MetricTile(title: "累计能耗", value: model.energykWh.map { String(format: "%.1f kWh", $0) } ?? "—", systemImage: "sum"),
            MetricTile(title: "功耗上限", value: Format.watts(model.capWatts), subtitle: model.capEnabled == true ? "已启用" : "未启用", systemImage: "gauge"),
        ])
    }

    private var historyChart: some View {
        SectionCard(title: "功耗曲线", systemImage: "chart.xyaxis.line") {
            if model.samples.count < 2 {
                Text("开启“实时采样”后在此显示功耗曲线。")
                    .foregroundStyle(.secondary)
            } else {
                Chart(model.samples) { sample in
                    LineMark(
                        x: .value("时间", sample.date),
                        y: .value("功耗 (W)", sample.watts)
                    )
                    .interpolationMethod(.monotone)
                    AreaMark(
                        x: .value("时间", sample.date),
                        y: .value("功耗 (W)", sample.watts)
                    )
                    .opacity(0.15)
                }
                .frame(height: 200)
            }
        }
    }

    private var actionsSection: some View {
        SectionCard(title: "电源操作", systemImage: "power") {
            VStack(alignment: .leading, spacing: 8) {
                Text("所有操作都会在执行前二次确认。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(resetTypes, id: \.0) { item in
                        Button(item.1, role: item.2 ? .destructive : nil) {
                            pendingReset = item.0
                        }
                    }
                }
            }
        }
    }

    private var suppliesSection: some View {
        SectionCard(title: "电源设备（\(model.supplies.count)）", systemImage: "powerplug") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.supplies) { supply in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(supply.json.string(at: "Name") ?? supply.id)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            HealthBadge(state: supply.health)
                        }
                        KeyValueRow(key: "型号", value: supply.json.string(at: "Model"))
                        KeyValueRow(key: "额定功率", value: Format.watts(supply.json.double(at: "PowerCapacityWatts")))
                        KeyValueRow(key: "输入功率", value: Format.watts(supply.json.double(at: "PowerInputWatts")))
                        KeyValueRow(key: "输出功率", value: Format.watts(supply.json.double(at: "LastPowerOutputWatts")))
                        KeyValueRow(key: "固件", value: supply.json.string(at: "FirmwareVersion"))
                        KeyValueRow(key: "序列号", value: supply.json.string(at: "SerialNumber"))
                    }
                    .padding(.vertical, 6)
                    Divider()
                }
            }
        }
    }

    private var redundancySection: some View {
        SectionCard(title: "冗余", systemImage: "arrow.triangle.branch") {
            if model.redundancy.isEmpty {
                Text("设备未返回冗余信息。")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.redundancy.enumerated()), id: \.offset) { _, item in
                        KeyValueRow(key: item.string(at: "Name") ?? "冗余组", value: "\(item.string(at: "Mode").orDash) · \(item.string(at: "Status.State").orDash)")
                        Divider()
                    }
                }
            }
        }
    }

    private var rawSection: some View {
        SectionCard(title: "原始属性（Power）", systemImage: "curlybraces") {
            JSONDetailList(json: model.power?.json ?? .object([:]))
        }
    }
}
