// SPDX-License-Identifier: Apache-2.0
//
//  LifecycleView.swift
//  RackPilot
//
//  Lifecycle Controller: configuration export/import through the Dell OEM
//  actions, installed software inventory and the LC job service.
//

import SwiftUI

@MainActor
final class LifecycleViewModel: FeatureViewModel {
    @Published var manager: RedfishResource?
    @Published var shareType = "HTTP"
    @Published var shareAddress = ""
    @Published var shareName = ""
    @Published var shareUser = ""
    @Published var sharePassword = ""
    @Published var exportFormat = "XML"
    @Published var exportUse = "Default"
    @Published var includeInExport = "Default"
    @Published var actionMessage: String?
    @Published var preview: JSONValue?

    func load(service: iDRACService) async {
        await perform {
            self.manager = try await service.manager()
        }
    }

    var oemActions: [RedfishAction] {
        (manager?.actions.values.filter { $0.name.contains("SystemConfiguration") } ?? [])
            .sorted { $0.name < $1.name }
    }

    private var shareParameters: [String: Any] {
        var params: [String: Any] = ["ShareType": shareType]
        if !shareAddress.isEmpty { params["Address"] = shareAddress }
        if !shareName.isEmpty { params["FileName"] = shareName }
        if !shareUser.isEmpty { params["UserName"] = shareUser }
        if !sharePassword.isEmpty { params["Password"] = sharePassword }
        return params
    }

    func exportConfiguration(service: iDRACService) async {
        let ok = await performAction {
            let job = try await service.exportSystemConfiguration(
                target: self.shareParameters,
                exportFormat: self.exportFormat,
                exportUse: self.exportUse,
                includeInExport: self.includeInExport
            )
            self.actionMessage = "导出任务已创建：\(job ?? "未知任务")"
        }
        if !ok { actionMessage = nil }
    }

    func previewImport(service: iDRACService) async {
        let ok = await performAction {
            let result = try await service.previewSystemConfigurationImport(shareParameters: self.shareParameters)
            self.preview = result
        }
        actionMessage = ok ? "已获取导入预览（未应用任何更改）。" : nil
    }

    func importConfiguration(service: iDRACService) async {
        let ok = await performAction {
            let job = try await service.importSystemConfiguration(shareParameters: self.shareParameters)
            self.actionMessage = "导入任务已创建：\(job ?? "未知任务")"
        }
        if !ok { actionMessage = nil }
    }
}

struct LifecycleView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = LifecycleViewModel()
    @State private var pendingOperation: String?

    var body: some View {
        FeatureScaffold(
            title: "Lifecycle Controller",
            subtitle: "系统配置导出 / 导入",
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: model.manager != nil,
            refresh: { await reload() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                if let message = model.actionMessage {
                    Label(message, systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
                SectionCard(title: "可用 OEM 动作", systemImage: "gearshape.2") {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.oemActions, id: \.name) { action in
                            KeyValueRow(key: action.displayName, value: action.target)
                            Divider()
                        }
                        if model.oemActions.isEmpty {
                            Text("设备未返回系统配置相关动作。")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                SectionCard(title: "共享参数", systemImage: "externaldrive.connected.to.line.below") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("共享类型", selection: $model.shareType) {
                            ForEach(["LOCAL", "HTTP", "HTTPS", "NFS", "CIFS"], id: \.self) { Text($0).tag($0) }
                        }
                        TextField("地址（IP 或主机名）", text: $model.shareAddress)
                        TextField("文件名", text: $model.shareName)
                        TextField("用户名", text: $model.shareUser)
                        SecureField("密码", text: $model.sharePassword)
                        Picker("导出格式", selection: $model.exportFormat) {
                            ForEach(["XML", "JSON"], id: \.self) { Text($0).tag($0) }
                        }
                        Picker("导出用途", selection: $model.exportUse) {
                            ForEach(["Default", "Clone", "Replace"], id: \.self) { Text($0).tag($0) }
                        }
                        Picker("包含内容", selection: $model.includeInExport) {
                            ForEach(["Default", "IncludeReadOnly", "IncludePasswordHashValues"], id: \.self) { Text($0).tag($0) }
                        }
                        HStack {
                            Button("导出配置") { pendingOperation = "export" }
                            Button("导入预览") {
                                Task { await model.previewImport(service: environment.service!) }
                            }
                            Button("导入配置", role: .destructive) { pendingOperation = "import" }
                        }
                        if let preview = model.preview {
                            SectionCard(title: "导入预览", systemImage: "doc.text.magnifyingglass") {
                                JSONDetailList(json: preview)
                            }
                        }
                        Text("导出/导入会在设备上创建配置任务，可能重启主机。密码仅用于本次请求，不会保存。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .textFieldStyle(.roundedBorder)
                }
            }
        }
        .task {
            model.reloadHandler = { [weak model] in await model?.load(service: environment.service!) }
            await reload()
        }
        .sheet(item: Binding(get: { pendingOperation.map { Operation(kind: $0) } }, set: { pendingOperation = $0?.kind })) { operation in
            DestructiveConfirmation(
                title: operation.kind == "export" ? "确认导出系统配置" : "确认导入系统配置",
                message: operation.kind == "export"
                    ? "将在设备上创建导出任务。"
                    : "导入配置会覆盖设备当前设置，可能导致主机重启或管理连接中断。",
                confirmTitle: operation.kind == "export" ? "导出" : "导入",
                onConfirm: {
                    let kind = operation.kind
                    pendingOperation = nil
                    Task {
                        if kind == "export" {
                            await model.exportConfiguration(service: environment.service!)
                        } else {
                            await model.importConfiguration(service: environment.service!)
                        }
                    }
                },
                onCancel: { pendingOperation = nil }
            )
        }
    }

    private struct Operation: Identifiable {
        var kind: String
        var id: String { kind }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }
}
