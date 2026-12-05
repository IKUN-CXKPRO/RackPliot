// SPDX-License-Identifier: Apache-2.0
//
//  DashboardView.swift
//  RackPilot
//
//  System overview: health, power, thermals, storage summary, recent events and
//  the quick actions that are safe to trigger from a dashboard.
//

import SwiftUI

@MainActor
final class DashboardViewModel: FeatureViewModel {
    @Published var system: RedfishResource?
    @Published var chassis: RedfishResource?
    @Published var manager: RedfishResource?
    @Published var power: RedfishResource?
    @Published var thermal: RedfishResource?
    @Published var storageControllers: [RedfishResource] = []
    @Published var driveCount = 0
    @Published var volumeCount = 0
    @Published var recentEvents: [LogEntry] = []
    @Published var healthRollup: HealthState = .unknown
    @Published var indicatorLED = "Off"
    @Published var powerState = "-"
    @Published var actionMessage: String?

    func load(service: iDRACService) async {
        await perform {
            async let systemTask = service.system()
            async let chassisTask = service.chassis()
            async let managerTask = service.manager()
            async let powerTask = service.power()
            async let thermalTask = service.thermal()
            let (system, chassis, manager) = try await (systemTask, chassisTask, managerTask)
            self.system = system
            self.chassis = chassis
            self.manager = manager
            self.power = try? await powerTask
            self.thermal = try? await thermalTask
            self.powerState = system.json.string(at: "PowerState") ?? "-"
            // Only Off/Blinking are valid here; treat anything else as off.
            let raw = system.json.string(at: "IndicatorLED") ?? "Off"
            self.indicatorLED = IndicatorLEDState(rawValue: raw)?.rawValue ?? "Off"
            self.healthRollup = HealthState.rollup([system.healthRollup, chassis.healthRollup, manager.health])

            let controllers = (try? await service.storageControllers()) ?? []
            self.storageControllers = controllers
            // iDRAC7 embeds drives in the controller resource itself
            // (`Drives` plus `Drives@odata.count`); there is no `/Drives` sub-collection,
            // so requesting one returned 404 and the count stayed at zero. Volumes *are*
            // a separate collection, which is why only that one showed a value.
            self.driveCount = controllers.reduce(0) { total, controller in
                // Direct key lookup: `int(at:)` treats "." as a path separator and
                // "Drives@odata.count" contains a dot, so the path form would miss.
                let count = controller.json["Drives@odata.count"]?.intValue
                    ?? controller.json["Drives"]?.arrayValue?.count
                    ?? 0
                return total + count
            }
            self.volumeCount = await service.memberCount(
                of: controllers.map { $0.path + "/Volumes" }
            )

            // The overview only shows a dozen entries. Reading 400 of them meant eight
            // sequential pages at ~0.5 s each, which is what made the overview slow.
            let entries = (try? await service.logEntries(
                entriesPath: iDRACPath.selEntries,
                limit: 12,
                pageSize: 50
            )) ?? []
            self.recentEvents = entries
                .sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
                .prefix(12)
                .map { $0 }
        }
    }

    /// Toggles the identify LED.
    ///
    /// Only `Off` and `Blinking` exist on this firmware, and the state is always
    /// re-read afterwards so the button reflects the device rather than a guess.
    func toggleIndicatorLED(service: iDRACService) async {
        let target: IndicatorLEDState = indicatorLED == IndicatorLEDState.blinking.rawValue ? .off : .blinking
        let ok = await performAction {
            try await service.setIndicatorLED(target)
            // Re-read so the button reflects the device, not the request.
            let refreshed = try await service.system()
            let raw = refreshed.json.string(at: "IndicatorLED") ?? target.rawValue
            self.indicatorLED = IndicatorLEDState(rawValue: raw)?.rawValue ?? target.rawValue
        }
        actionMessage = ok ? "标识 LED 已设置为\(target.title)。" : nil
    }

    func reset(_ type: String, service: iDRACService) async {
        let ok = await performAction {
            try await service.resetSystem(type)
            try await Task.sleep(nanoseconds: 2_000_000_000)
            let refreshed = try await service.system()
            self.powerState = refreshed.json.string(at: "PowerState") ?? self.powerState
        }
        actionMessage = ok ? "已提交电源操作：\(type)。" : nil
    }

    var powerConsumptionWatts: Double? {
        power?.json["PowerControl"]?.arrayValue?.first?.double(at: "PowerConsumedWatts")
    }

    var powerCapWatts: Double? {
        power?.json["PowerControl"]?.arrayValue?.first?.double(at: "PowerLimit.LimitInWatts")
    }

    var averageWatts: Double? {
        power?.json["PowerControl"]?.arrayValue?.first?.double(at: "PowerMetrics.AverageConsumedWatts")
    }

    var peakWatts: Double? {
        power?.json["PowerControl"]?.arrayValue?.first?.double(at: "PowerMetrics.MaxConsumedWatts")
    }

    var inletTemperature: Double? {
        thermal?.json["Temperatures"]?.arrayValue?
            .first { $0.string(at: "Name")?.contains("Inlet") == true }?
            .double(at: "ReadingCelsius")
    }

    var exhaustTemperature: Double? {
        thermal?.json["Temperatures"]?.arrayValue?
            .first { $0.string(at: "Name")?.contains("Exhaust") == true }?
            .double(at: "ReadingCelsius")
    }

    var fanCount: Int {
        thermal?.json["Fans"]?.arrayValue?.count ?? 0
    }
}

struct DashboardView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = DashboardViewModel()
    @State private var pendingReset: String?

    var body: some View {
        FeatureScaffold(
            title: "系统概览",
            subtitle: model.system?.json.string(at: "Model"),
            source: "Redfish",
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: model.system != nil,
            refresh: { await reload() },
            toolbar: AnyView(EmptyView())
        ) {
            VStack(alignment: .leading, spacing: 16) {
                if let message = model.actionMessage {
                    Label(message, systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
                // Identity first: model, service tag and versions are what the user
                // checks when opening the overview, before the live metrics.
                inventorySection
                statusTiles
                quickActions
                healthSection
                recentEventsSection
            }
        }
        .task { await reload() }
        .sheet(item: Binding(get: { pendingReset.map { ResetRequest(type: $0) } }, set: { pendingReset = $0?.type })) { request in
            DestructiveConfirmation(
                title: "确认电源操作",
                message: "即将向服务器提交 \(request.type) 操作，可能导致业务中断。",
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
        await environment.refreshSummary()
    }

    // MARK: - Sections

    private var statusTiles: some View {
        MetricGrid(tiles: [
            MetricTile(
                title: "健康状态",
                value: model.healthRollup.label,
                systemImage: "heart.text.square",
                state: model.healthRollup
            ),
            MetricTile(title: "电源状态", value: model.powerState, systemImage: "power"),
            MetricTile(
                title: "当前功耗",
                value: Format.watts(model.powerConsumptionWatts),
                subtitle: "峰值 \(Format.watts(model.peakWatts))",
                systemImage: "bolt"
            ),
            MetricTile(
                title: "进风温度",
                value: Format.temperature(model.inletTemperature),
                subtitle: "排风 \(Format.temperature(model.exhaustTemperature))",
                systemImage: "thermometer"
            ),
            MetricTile(
                title: "风扇",
                value: "\(model.fanCount) 个",
                systemImage: "fan"
            ),
            MetricTile(
                title: "存储",
                value: "\(model.driveCount) 盘 / \(model.volumeCount) 卷",
                subtitle: model.storageControllers.first?.json.string(at: "Description"),
                systemImage: "internaldrive"
            ),
        ])
    }

    private var quickActions: some View {
        SectionCard(title: "快速操作", systemImage: "bolt.circle") {
            HStack(spacing: 10) {
                Button("开机") { pendingReset = "On" }
                    .disabled(model.powerState == "On")
                Button("正常关机") { pendingReset = "GracefulShutdown" }
                    .disabled(model.powerState != "On")
                Button("强制关机", role: .destructive) { pendingReset = "ForceOff" }
                    .disabled(model.powerState != "On")
                Button("热重启", role: .destructive) { pendingReset = "ForceRestart" }
                    .disabled(model.powerState != "On")
                Divider().frame(height: 20)
                Button(model.indicatorLED == "Blinking" ? "关闭标识 LED" : "点亮标识 LED") {
                    Task {
                        await model.toggleIndicatorLED(service: environment.service!)
                        await reload()
                    }
                }
            }
        }
    }

    private var healthSection: some View {
        SectionCard(title: "组件健康", systemImage: "stethoscope") {
            VStack(alignment: .leading, spacing: 6) {
                healthRow("系统", model.system?.healthRollup)
                healthRow("机箱", model.chassis?.healthRollup)
                healthRow("iDRAC", model.manager?.health)
                healthRow("电源", HealthState(raw: model.power?.json.string(at: "Status.Health")))
                healthRow("散热", HealthState(raw: model.thermal?.json.string(at: "Status.Health")))
            }
        }
    }

    private func healthRow(_ name: String, _ state: HealthState?) -> some View {
        HStack {
            Text(name)
            Spacer()
            HealthBadge(state: state ?? .unknown)
        }
    }

    private var recentEventsSection: some View {
        SectionCard(title: "最近事件（SEL）", systemImage: "clock.arrow.circlepath") {
            if model.recentEvents.isEmpty {
                Text("没有读取到事件。")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.recentEvents) { entry in
                        HStack(alignment: .top, spacing: 10) {
                            Text(Format.rawDate(entry.createdRaw))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 150, alignment: .leading)
                            Text(entry.message)
                                .textSelection(.enabled)
                            Spacer()
                        }
                        Divider()
                    }
                }
            }
        }
    }

    private var inventorySection: some View {
        SectionCard(title: "版本与标识", systemImage: "number") {
            VStack(alignment: .leading, spacing: 0) {
                KeyValueRow(key: "型号", value: model.system?.json.string(at: "Model"))
                KeyValueRow(key: "服务标签", value: model.system?.json.string(at: "SKU"))
                KeyValueRow(key: "主机名", value: model.system?.json.string(at: "HostName"))
                KeyValueRow(key: "BIOS", value: model.system?.json.string(at: "BiosVersion"))
                KeyValueRow(key: "iDRAC 固件", value: model.manager?.json.string(at: "FirmwareVersion"))
                KeyValueRow(key: "CPU", value: model.system?.json.string(at: "ProcessorSummary.Model"))
                KeyValueRow(key: "内存总量", value: Format.gigabytes(model.system?.json.double(at: "MemorySummary.TotalSystemMemoryGiB")))
                KeyValueRow(key: "iDRAC 时间", value: model.manager?.json.string(at: "DateTime"))
            }
        }
    }
}
