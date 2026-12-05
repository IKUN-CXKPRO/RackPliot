// SPDX-License-Identifier: Apache-2.0
//
//  SystemInfoView.swift
//  RackPilot
//
//  Full system resource view: identity, status, boot, processors/memory summary,
//  links and every raw property the device returns.
//

import SwiftUI

@MainActor
final class SystemInfoViewModel: FeatureViewModel {
    @Published var system: RedfishResource?
    @Published var chassis: RedfishResource?
    @Published var manager: RedfishResource?
    @Published var bootOptions: [RedfishResource] = []
    @Published var showRaw = false

    func load(service: iDRACService) async {
        await perform {
            self.system = try await service.system()
            self.chassis = try? await service.chassis()
            self.manager = try? await service.manager()
            self.bootOptions = (try? await service.bootOptions()) ?? []
        }
    }
}

struct SystemInfoView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = SystemInfoViewModel()

    var body: some View {
        FeatureScaffold(
            title: "系统信息",
            subtitle: model.system?.json.string(at: "Name"),
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: model.system != nil,
            refresh: { await reload() },
            toolbar: AnyView(
                Toggle("显示原始字段", isOn: $model.showRaw)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            )
        ) {
            if let system = model.system {
                VStack(alignment: .leading, spacing: 16) {
                    SectionCard(title: "标识", systemImage: "barcode") {
                        VStack(alignment: .leading, spacing: 0) {
                            KeyValueRow(key: "型号", value: system.json.string(at: "Model"))
                            KeyValueRow(key: "制造商", value: system.json.string(at: "Manufacturer"))
                            KeyValueRow(key: "服务标签", value: system.json.string(at: "SKU"))
                            KeyValueRow(key: "序列号", value: system.json.string(at: "SerialNumber"))
                            KeyValueRow(key: "部件号", value: system.json.string(at: "PartNumber"))
                            KeyValueRow(key: "资产标签", value: system.json.string(at: "AssetTag"))
                            KeyValueRow(key: "主机名", value: system.json.string(at: "HostName"))
                            KeyValueRow(key: "UUID", value: system.json.string(at: "UUID"), monospaced: true)
                        }
                    }

                    SectionCard(title: "状态", systemImage: "heart.text.square") {
                        VStack(alignment: .leading, spacing: 0) {
                            KeyValueRow(key: "健康", value: system.healthRollup.label)
                            KeyValueRow(key: "状态", value: system.state)
                            KeyValueRow(key: "电源", value: system.json.string(at: "PowerState"))
                            KeyValueRow(key: "标识 LED", value: system.json.string(at: "IndicatorLED"))
                            KeyValueRow(key: "系统类型", value: system.json.string(at: "SystemType"))
                        }
                    }

                    SectionCard(title: "处理器与内存", systemImage: "cpu") {
                        VStack(alignment: .leading, spacing: 0) {
                            KeyValueRow(key: "处理器型号", value: system.json.string(at: "ProcessorSummary.Model"))
                            KeyValueRow(key: "插槽数", value: system.json.string(at: "ProcessorSummary.Count"))
                            KeyValueRow(key: "逻辑核心数", value: system.json.string(at: "ProcessorSummary.LogicalProcessorCount"))
                            KeyValueRow(key: "内存总量", value: Format.gigabytes(system.json.double(at: "MemorySummary.TotalSystemMemoryGiB")))
                            KeyValueRow(key: "内存健康", value: system.json.string(at: "MemorySummary.Status.HealthRollup"))
                        }
                    }

                    SectionCard(title: "启动", systemImage: "poweron") {
                        VStack(alignment: .leading, spacing: 6) {
                            KeyValueRow(key: "启动模式", value: system.json.string(at: "Boot.BootSourceOverrideMode"))
                            KeyValueRow(key: "启动顺序", value: system.json["Boot"]?["BootOrder"]?.displayString)
                            KeyValueRow(key: "一次性启动", value: system.json.string(at: "Boot.BootSourceOverrideTarget"))
                            if !model.bootOptions.isEmpty {
                                Divider()
                                ForEach(model.bootOptions) { option in
                                    KeyValueRow(
                                        key: option.json.string(at: "Id") ?? option.id,
                                        value: option.json.string(at: "Description")
                                    )
                                }
                            }
                        }
                    }

                    if let manager = model.manager {
                        SectionCard(title: "iDRAC", systemImage: "gearshape") {
                            VStack(alignment: .leading, spacing: 0) {
                                KeyValueRow(key: "固件版本", value: manager.json.string(at: "FirmwareVersion"))
                                KeyValueRow(key: "型号", value: manager.json.string(at: "Model"))
                                KeyValueRow(key: "时间", value: manager.json.string(at: "DateTime"))
                                KeyValueRow(key: "时区偏移", value: manager.json.string(at: "DateTimeLocalOffset"))
                                KeyValueRow(key: "图形控制台", value: manager.json.string(at: "GraphicalConsole.ServiceEnabled"))
                                KeyValueRow(key: "命令行会话上限", value: manager.json.string(at: "CommandShell.MaxConcurrentSessions"))
                            }
                        }
                    }

                    if let chassis = model.chassis {
                        SectionCard(title: "机箱", systemImage: "server.rack") {
                            VStack(alignment: .leading, spacing: 0) {
                                KeyValueRow(key: "类型", value: chassis.json.string(at: "ChassisType"))
                                KeyValueRow(key: "型号", value: chassis.json.string(at: "Model"))
                                KeyValueRow(key: "健康", value: chassis.healthRollup.label)
                                KeyValueRow(key: "电源状态", value: chassis.json.string(at: "PowerState"))
                            }
                        }
                    }

                    if model.showRaw {
                        SectionCard(title: "原始属性（System）", systemImage: "curlybraces") {
                            JSONDetailList(json: system.json, includeOData: true)
                        }
                        if let chassis = model.chassis {
                            SectionCard(title: "原始属性（Chassis）", systemImage: "curlybraces") {
                                JSONDetailList(json: chassis.json, includeOData: true)
                            }
                        }
                        if let manager = model.manager {
                            SectionCard(title: "原始属性（Manager）", systemImage: "curlybraces") {
                                JSONDetailList(json: manager.json, includeOData: true)
                            }
                        }
                    }
                }
            }
        }
        .task { await reload() }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }
}
