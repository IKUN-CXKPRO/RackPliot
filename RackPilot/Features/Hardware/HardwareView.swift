// SPDX-License-Identifier: Apache-2.0
//
//  HardwareView.swift
//  RackPilot
//
//  Hardware inventory: processors, memory modules, PCIe devices/functions,
//  network adapters, power supplies, fans, voltage sensors and chassis assembly.
//

import SwiftUI

enum HardwareCategory: String, CaseIterable, Identifiable {
    case processors
    case memory
    case pcie
    case pcieFunctions
    case networkAdapters
    case powerSupplies
    case fans
    case voltages
    case assembly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .processors: return "处理器"
        case .memory: return "内存"
        case .pcie: return "PCIe 设备"
        case .pcieFunctions: return "PCIe 功能"
        case .networkAdapters: return "网络适配器"
        case .powerSupplies: return "电源设备"
        case .fans: return "风扇"
        case .voltages: return "电压传感器"
        case .assembly: return "机箱组件"
        }
    }

    var columns: [(title: String, keyPath: String)] {
        switch self {
        case .processors:
            return [("型号", "Model"), ("插槽", "Socket"), ("核心", "TotalCores"), ("线程", "TotalThreads"), ("主频 MHz", "MaxSpeedMHz")]
        case .memory:
            return [("容量", "CapacityMiB"), ("类型", "MemoryType"), ("速率", "OperatingSpeedMhz"), ("厂商", "Manufacturer"), ("序列号", "SerialNumber")]
        case .pcie:
            return [("名称", "Name"), ("厂商", "Manufacturer"), ("型号", "Model"), ("类型", "DeviceType"), ("插槽", "SlotId")]
        case .pcieFunctions:
            return [("功能", "FunctionType"), ("设备", "DeviceClass"), ("厂商", "Manufacturer"), ("速率", "MaxSpeedGbps")]
        case .networkAdapters:
            return [("型号", "Model"), ("厂商", "Manufacturer"), ("接口", "InterfaceType"), ("序列号", "SerialNumber")]
        case .powerSupplies:
            return [("型号", "Model"), ("额定功率", "PowerCapacityWatts"), ("输入", "PowerInputWatts"), ("输出", "LastPowerOutputWatts"), ("固件", "FirmwareVersion")]
        case .fans:
            return [("转速", "Reading"), ("上限", "MaxReadingRange"), ("下限", "MinReadingRange"), ("状态", "Status.State")]
        case .voltages:
            return [("读数", "ReadingVolts"), ("上限", "UpperThresholdCritical"), ("下限", "LowerThresholdCritical"), ("状态", "Status.State")]
        case .assembly:
            return []
        }
    }
}

@MainActor
final class HardwareViewModel: FeatureViewModel {
    @Published var resources: [HardwareCategory: [RedfishResource]] = [:]
    @Published var assembly: RedfishResource?
    @Published var selected: HardwareCategory = .processors
    @Published var searchText = ""

    func load(service: iDRACService) async {
        await perform {
            var result: [HardwareCategory: [RedfishResource]] = [:]
            result[.processors] = (try? await service.processors()) ?? []
            result[.memory] = (try? await service.memoryModules()) ?? []
            result[.pcie] = (try? await service.pcieDevices()) ?? []
            result[.pcieFunctions] = (try? await service.pcieFunctions()) ?? []
            result[.networkAdapters] = (try? await service.networkAdapters()) ?? []
            result[.powerSupplies] = (try? await service.powerSupplies()) ?? []
            result[.fans] = (try? await service.fans()) ?? []
            result[.voltages] = (try? await service.voltages()) ?? []
            self.resources = result
            self.assembly = try? await service.assembly()
        }
    }

    func items(for category: HardwareCategory) -> [RedfishResource] {
        let list = resources[category] ?? []
        guard !searchText.isEmpty else { return list }
        return list.filter { resource in
            resource.json.displayString?.localizedCaseInsensitiveContains(searchText) == true
                || resource.path.localizedCaseInsensitiveContains(searchText)
        }
    }
}

struct HardwareView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = HardwareViewModel()
    @State private var selectedResource: RedfishResource?

    var body: some View {
        FeatureScaffold(
            title: "硬件清册",
            subtitle: "全部数据直接来自设备资源",
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: !model.resources.isEmpty,
            refresh: { await reload() },
            toolbar: AnyView(
                TextField("搜索", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            )
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("类别", selection: $model.selected) {
                    ForEach(HardwareCategory.allCases) { category in
                        Text("\(category.title)（\(model.resources[category]?.count ?? 0)）")
                            .tag(category)
                    }
                }
                .pickerStyle(.segmented)

                if model.selected == .assembly {
                    if let assembly = model.assembly {
                        SectionCard(title: "Assembly", systemImage: "shippingbox") {
                            JSONDetailList(json: assembly.json)
                        }
                    } else {
                        EmptyStateView(title: "没有 Assembly 数据", systemImage: "shippingbox")
                    }
                } else {
                    ResourceTable(
                        resources: model.items(for: model.selected),
                        columns: model.selected.columns
                    )
                    .frame(minHeight: 380)
                }
            }
        }
        .task {
            model.reloadHandler = { [weak model] in await model?.load(service: environment.service!) }
            await reload()
        }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }
}
