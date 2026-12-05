// SPDX-License-Identifier: Apache-2.0
//
//  FirmwareView.swift
//  RackPilot
//
//  Firmware inventory and manual update. RackPilot never starts an update on its
//  own: the user picks the image and confirms explicitly.
//

import SwiftUI

@MainActor
final class FirmwareViewModel: FeatureViewModel {
    @Published var inventory: [RedfishResource] = []
    @Published var updateService: RedfishResource?
    @Published var searchText = ""
    @Published var actionMessage: String?

    func load(service: iDRACService) async {
        await perform {
            self.updateService = try? await service.updateService()
            self.inventory = try await service.firmwareInventory()
        }
    }

    var filtered: [RedfishResource] {
        guard !searchText.isEmpty else { return inventory }
        return inventory.filter {
            $0.json.displayString?.localizedCaseInsensitiveContains(searchText) == true
        }
    }

    func upload(fileURL: URL, service: iDRACService) async {
        let ok = await performAction {
            let data = try Data(contentsOf: fileURL)
            let location = try await service.uploadFirmware(data: data)
            self.actionMessage = "镜像已上传，任务位置：\(location ?? "未知")"
        }
        if !ok { actionMessage = nil }
    }
}

struct FirmwareView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = FirmwareViewModel()
    @State private var showFilePicker = false
    @State private var pendingFile: URL?
    @State private var showConfirm = false

    var body: some View {
        FeatureScaffold(
            title: "固件",
            subtitle: "\(model.inventory.count) 个组件",
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: !model.inventory.isEmpty || model.updateService != nil,
            refresh: { await reload() },
            toolbar: AnyView(
                HStack {
                    TextField("搜索", text: $model.searchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                    Button("选择固件镜像…") { showFilePicker = true }
                }
            )
        ) {
            VStack(alignment: .leading, spacing: 16) {
                if let message = model.actionMessage {
                    Label(message, systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
                if let service = model.updateService {
                    SectionCard(title: "更新服务", systemImage: "arrow.down.circle") {
                        VStack(alignment: .leading, spacing: 0) {
                            KeyValueRow(key: "服务启用", value: service.json.string(at: "ServiceEnabled"))
                            KeyValueRow(key: "HTTP 推送地址", value: service.json.string(at: "HttpPushUri"))
                            ForEach(service.actions.values.sorted(by: { $0.name < $1.name }), id: \.name) { action in
                                KeyValueRow(key: action.displayName, value: action.target)
                            }
                        }
                    }
                }
                SectionCard(title: "已安装固件", systemImage: "list.bullet") {
                    Table(model.filtered) {
                        TableColumn("组件") { item in
                            Text(item.json.string(at: "Name") ?? item.id)
                        }
                        TableColumn("版本") { item in
                            Text(item.json.string(at: "Version") ?? "—")
                        }
                        TableColumn("更新日期") { item in
                            Text(Format.rawDate(item.json.string(at: "UpdateDate")))
                        }
                        TableColumn("状态") { item in
                            HealthBadge(state: item.health)
                        }
                    }
                    .frame(minHeight: 360)
                }
            }
        }
        .task { await reload() }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.data]) { result in
            if case let .success(url) = result {
                pendingFile = url
                showConfirm = true
            }
        }
        .sheet(isPresented: $showConfirm) {
            DestructiveConfirmation(
                title: "确认上传并更新固件",
                message: "将上传 \(pendingFile?.lastPathComponent ?? "") 到 iDRAC。固件更新可能导致设备重启，请确认已获得授权并有带外访问手段。",
                confirmTitle: "上传并更新",
                onConfirm: {
                    showConfirm = false
                    if let url = pendingFile {
                        Task { await model.upload(fileURL: url, service: environment.service!) }
                    }
                },
                onCancel: { showConfirm = false }
            )
        }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }
}
