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

    /// Installs an already uploaded image or rolls back, using the Dell OEM action.
    func install(installUpon: String, imageURI: String?, service: iDRACService) async {
        let ok = await performAction {
            let job = try await service.installFirmware(installUpon: installUpon, imageURI: imageURI)
            self.actionMessage = "安装任务已创建：\(job ?? "未知任务")"
        }
        if !ok { actionMessage = nil }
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
    @State private var installUpon = "Now"
    @State private var installURI = ""
    @State private var showInstallConfirm = false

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
                    Picker("生效时机", selection: $installUpon) {
                        ForEach(["Now", "NowAndReboot", "NextReboot"], id: \.self) { Text($0).tag($0) }
                    }
                    .frame(width: 170)
                    Button("安装/回滚…") { showInstallConfirm = true }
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
        .task {
            model.reloadHandler = { [weak model] in await model?.load(service: environment.service!) }
            await reload()
        }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.data]) { result in
            if case let .success(url) = result {
                pendingFile = url
                showConfirm = true
            }
        }
        .sheet(isPresented: $showInstallConfirm) {
            VStack(alignment: .leading, spacing: 12) {
                Text("安装或回滚固件").font(.headline)
                TextField("镜像 URI（留空表示使用设备上已上传的镜像）", text: $installURI)
                    .textFieldStyle(.roundedBorder)
                Text("生效时机：\(installUpon)。固件安装可能导致设备重启，请确认已获得授权。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("取消") { showInstallConfirm = false }
                    Button("提交", role: .destructive) {
                        showInstallConfirm = false
                        let uri = installURI.isEmpty ? nil : installURI
                        Task { await model.install(installUpon: installUpon, imageURI: uri, service: environment.service!) }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 480)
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
