// SPDX-License-Identifier: Apache-2.0
//
//  StorageView.swift
//  RackPilot
//
//  Storage controllers, physical disks, virtual disks and the operations the
//  current PERC controller actually exposes through Redfish.
//

import SwiftUI

@MainActor
final class StorageViewModel: FeatureViewModel {
    @Published var controllers: [RedfishResource] = []
    @Published var selectedController: String?
    @Published var drives: [RedfishResource] = []
    @Published var volumes: [RedfishResource] = []
    @Published var enclosures: [RedfishResource] = []
    @Published var selectedDrive: RedfishResource?
    @Published var selectedVolume: RedfishResource?
    @Published var actionMessage: String?

    func load(service: iDRACService) async {
        await perform {
            let controllers = try await service.storageControllers()
            self.controllers = controllers
            if self.selectedController == nil { self.selectedController = controllers.first?.path }
            await self.loadController(service: service)
            self.enclosures = (try? await service.enclosures()) ?? []
        }
    }

    func loadController(service: iDRACService) async {
        guard let path = selectedController else { return }
        drives = (try? await service.drives(in: path)) ?? []
        volumes = (try? await service.volumes(in: path)) ?? []
    }

    func invoke(actionName: String, on resource: RedfishResource, payload: [String: Any], service: iDRACService, successMessage: String) async {
        let ok = await performAction {
            guard let target = resource.action(named: actionName)?.target else {
                throw RackPilotError.unsupported(actionName)
            }
            _ = try await service.redfish.invoke(target, json: payload)
            try await Task.sleep(nanoseconds: 1_500_000_000)
            await self.loadController(service: service)
        }
        actionMessage = ok ? successMessage : nil
    }
}

struct StorageView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = StorageViewModel()
    @State private var pendingAction: PendingStorageAction?

    private struct PendingStorageAction: Identifiable {
        let id = UUID()
        var title: String
        var message: String
        var confirmTitle: String
        var actionName: String
        var resource: RedfishResource
        var payload: [String: Any]
        var successMessage: String
    }

    var body: some View {
        FeatureScaffold(
            title: "存储",
            subtitle: model.controllers.first?.json.string(at: "Description"),
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: !model.controllers.isEmpty,
            refresh: { await reload() },
            toolbar: AnyView(
                Picker("控制器", selection: Binding(
                    get: { model.selectedController ?? "" },
                    set: { newValue in
                        model.selectedController = newValue.isEmpty ? nil : newValue
                        Task { await model.loadController(service: environment.service!) }
                    }
                )) {
                    ForEach(model.controllers) { controller in
                        Text(controller.json.string(at: "Description") ?? controller.id)
                            .tag(controller.path)
                    }
                }
                .frame(width: 260)
            )
        ) {
            VStack(alignment: .leading, spacing: 16) {
                if let message = model.actionMessage {
                    Label(message, systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
                controllersSection
                volumesSection
                drivesSection
                enclosuresSection
                limitationsSection
            }
        }
        .task {
            model.reloadHandler = { [weak model] in await model?.load(service: environment.service!) }
            await reload()
        }
        .sheet(item: $pendingAction) { action in
            DestructiveConfirmation(
                title: action.title,
                message: action.message,
                confirmTitle: action.confirmTitle,
                onConfirm: {
                    pendingAction = nil
                    Task {
                        await model.invoke(
                            actionName: action.actionName,
                            on: action.resource,
                            payload: action.payload,
                            service: environment.service!,
                            successMessage: action.successMessage
                        )
                    }
                },
                onCancel: { pendingAction = nil }
            )
        }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }

    // MARK: - Sections

    private var controllersSection: some View {
        SectionCard(title: "RAID 控制器", systemImage: "internaldrive") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.controllers) { controller in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(controller.json.string(at: "Description") ?? controller.id)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            HealthBadge(state: controller.health)
                        }
                        ForEach(controller.json["StorageControllers"]?.arrayValue ?? [], id: \.self) { item in
                            KeyValueRow(key: "控制器", value: item.string(at: "Name"))
                            KeyValueRow(key: "固件", value: item.string(at: "FirmwareVersion"))
                            KeyValueRow(key: "缓存大小", value: Format.bytes(item.int(at: "MemorySizeMiB").map { $0 * 1024 * 1024 }))
                            KeyValueRow(key: "电池", value: item.string(at: "Battery.Mode"))
                            KeyValueRow(key: "支持 RAID", value: item["SupportedRAIDTypes"]?.displayString)
                        }
                    }
                    .padding(.vertical, 6)
                    Divider()
                }
            }
        }
    }

    private var volumesSection: some View {
        SectionCard(title: "虚拟磁盘（\(model.volumes.count)）", systemImage: "square.stack") {
            if model.volumes.isEmpty {
                Text("没有虚拟磁盘。")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.volumes) { volume in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(volume.json.string(at: "Name") ?? volume.id)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                HealthBadge(state: volume.health)
                            }
                            KeyValueRow(key: "容量", value: Format.bytes(volume.json.int(at: "CapacityBytes")))
                            KeyValueRow(key: "RAID 类型", value: volume.json.string(at: "VolumeType"))
                            KeyValueRow(key: "条带大小", value: Format.bytes(volume.json.int(at: "OptimumIOSizeBytes")))
                            KeyValueRow(key: "加密", value: volume.json.string(at: "Encrypted"))
                            KeyValueRow(key: "运行状态", value: volume.json["Operations"]?.displayString)
                            HStack(spacing: 8) {
                                ForEach(volume.actions.values.sorted(by: { $0.name < $1.name }), id: \.name) { action in
                                    Button(action.displayName) {
                                        pendingAction = PendingStorageAction(
                                            title: "确认存储操作",
                                            message: "将在 \(volume.json.string(at: "Name") ?? volume.id) 上执行 \(action.displayName)，可能影响数据可用性。",
                                            confirmTitle: "执行 \(action.displayName)",
                                            actionName: action.name,
                                            resource: volume,
                                            payload: payload(for: action),
                                            successMessage: "已提交 \(action.displayName)。"
                                        )
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                        .padding(.vertical, 6)
                        Divider()
                    }
                }
            }
        }
    }

    private var drivesSection: some View {
        SectionCard(title: "物理磁盘（\(model.drives.count)）", systemImage: "disc") {
            if model.drives.isEmpty {
                Text("没有物理磁盘。")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.drives) { drive in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(drive.json.string(at: "Name") ?? drive.id)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                HealthBadge(state: drive.health)
                            }
                            KeyValueRow(key: "型号", value: drive.json.string(at: "Model"))
                            KeyValueRow(key: "容量", value: Format.bytes(drive.json.int(at: "CapacityBytes")))
                            KeyValueRow(key: "介质 / 协议", value: "\(drive.json.string(at: "MediaType").orDash) / \(drive.json.string(at: "Protocol").orDash)")
                            KeyValueRow(key: "转速", value: Format.rpm(drive.json.int(at: "RotationSpeedRPM")))
                            KeyValueRow(key: "协商速率", value: drive.json.string(at: "NegotiatedSpeedGbs"))
                            KeyValueRow(key: "热备类型", value: drive.json.string(at: "HotspareType"))
                            KeyValueRow(key: "预测故障", value: drive.json.string(at: "FailurePredicted"))
                            KeyValueRow(key: "剩余寿命", value: Format.percent(drive.json.double(at: "PredictedMediaLifeLeftPercent")))
                            KeyValueRow(key: "序列号", value: drive.json.string(at: "SerialNumber"))
                            KeyValueRow(key: "位置", value: drive.json["Location"]?.displayString)
                            if !drive.actions.isEmpty {
                                HStack(spacing: 8) {
                                    ForEach(drive.actions.values.sorted(by: { $0.name < $1.name }), id: \.name) { action in
                                        Button(action.displayName, role: .destructive) {
                                            pendingAction = PendingStorageAction(
                                                title: "确认磁盘操作",
                                                message: "\(action.displayName) 将清除磁盘 \(drive.json.string(at: "Name") ?? drive.id) 上的全部数据，且不可恢复。",
                                                confirmTitle: "执行 \(action.displayName)",
                                                actionName: action.name,
                                                resource: drive,
                                                payload: [:],
                                                successMessage: "已提交 \(action.displayName)。"
                                            )
                                        }
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 6)
                        Divider()
                    }
                }
            }
        }
    }

    private var enclosuresSection: some View {
        SectionCard(title: "磁盘背板（\(model.enclosures.count)）", systemImage: "square.grid.3x3") {
            if model.enclosures.isEmpty {
                Text("没有背板信息。")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.enclosures) { enclosure in
                        KeyValueRow(
                            key: enclosure.json.string(at: "Name") ?? enclosure.id,
                            value: enclosure.json.string(at: "Model") ?? enclosure.json.string(at: "Description")
                        )
                        Divider()
                    }
                }
            }
        }
    }

    private var limitationsSection: some View {
        SectionCard(title: "能力说明", systemImage: "info.circle") {
            Text("""
            当前 iDRAC7 固件通过 Redfish 仅暴露存储的读取能力与少量动作（卷一致性检查、卷初始化、磁盘安全擦除）。
            虚拟磁盘创建/删除、外部配置导入、热备盘指派等操作在 Redfish 中没有对应 Action，
            已在 docs/FEATURE-PARITY.md 中标记为 Blocked，需通过 RACADM/WS-Man 通道补齐。
            """)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func payload(for action: RedfishAction) -> [String: Any] {
        if let values = action.allowable["InitializeType"], let first = values.first {
            return ["InitializeType": first]
        }
        return [:]
    }
}
