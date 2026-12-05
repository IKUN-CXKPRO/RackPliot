// SPDX-License-Identifier: Apache-2.0
//
//  LicensesView.swift
//  RackPilot
//
//  License inventory. iDRAC7 does not expose licenses over Redfish, so this page
//  reads the DCIM_License class through WS-Man.
//

import SwiftUI

@MainActor
final class LicensesViewModel: FeatureViewModel {
    @Published var licenses: [WSManInstance] = []
    @Published var software: [WSManInstance] = []

    func load(service: iDRACService) async {
        await perform {
            self.licenses = try await service.licenses()
        }
    }

    func loadSoftware(service: iDRACService) async {
        await perform {
            self.software = try await service.installedSoftware()
        }
    }
}

struct LicensesView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = LicensesViewModel()
    @State private var showSoftware = false

    var body: some View {
        FeatureScaffold(
            title: "许可证",
            subtitle: "通过 WS-Man 读取 DCIM_License",
            source: "WS-Man",
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: true,
            refresh: { await reload() },
            toolbar: AnyView(
                Toggle("显示已安装软件清单", isOn: $showSoftware)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: showSoftware) { _, enabled in
                        if enabled {
                            Task { await model.loadSoftware(service: environment.service!) }
                        }
                    }
            )
        ) {
            VStack(alignment: .leading, spacing: 16) {
                if model.licenses.isEmpty {
                    EmptyStateView(
                        title: "没有读取到许可证",
                        message: "设备可能未返回 DCIM_License 实例，或 WS-Man 暂时不可用。",
                        systemImage: "key"
                    )
                    .frame(minHeight: 200)
                } else {
                    ForEach(model.licenses) { license in
                        SectionCard(title: license.value("Name") ?? license.value("InstanceID") ?? "许可证", systemImage: "key") {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(license.displayPairs, id: \.0) { pair in
                                    KeyValueRow(key: pair.0, value: pair.1)
                                    Divider()
                                }
                            }
                        }
                    }
                }

                if showSoftware, !model.software.isEmpty {
                    SectionCard(title: "已安装软件（\(model.software.count)）", systemImage: "shippingbox") {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(model.software.prefix(200)) { item in
                                KeyValueRow(
                                    key: item.value("Name") ?? item.value("InstanceID") ?? "—",
                                    value: item.value("VersionString") ?? item.value("Version") ?? "—"
                                )
                                Divider()
                            }
                        }
                    }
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
