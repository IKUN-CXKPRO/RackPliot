// SPDX-License-Identifier: Apache-2.0

import SwiftUI

@MainActor
final class NativeConfigurationModel: FeatureViewModel {
    @Published var attributes: [ConfigurationAttribute] = []
    @Published var values: [String: String] = [:]
    @Published var instances: [String] = []
    @Published var message: String?
    private(set) var loadedGroup = ""

    var changes: [String: String] {
        Dictionary(uniqueKeysWithValues: attributes.compactMap { attribute in
            guard !attribute.isReadOnly, let value = values[attribute.key], value != attribute.value else { return nil }
            return (attribute.key, value)
        })
    }

    func load(group: String, service: iDRACService) async {
        attributes = []; instances = []; values = [:]; message = nil; loadedGroup = ""
        await perform {
            let attributes = try await service.configurationAttributes(group: group)
            guard !Task.isCancelled else { return }
            self.attributes = attributes
            self.values = Dictionary(uniqueKeysWithValues: attributes.map { ($0.key, $0.value) })
            if attributes.isEmpty { self.instances = try await service.configurationInstances(group: group) }
            self.loadedGroup = group
        }
    }

    func save(group: String, service: iDRACService) async {
        guard loadedGroup == group, !changes.isEmpty else { return }
        let changes = changes
        let ok = await performAction {
            let writeOnly = try await service.saveConfiguration(group: group, changes: changes)
            self.message = writeOnly ? "可读字段已回读验证；密码等只写字段已提交，仍需连接验证。" : "更改已保存并回读验证。"
        }
        if ok {
            let message = message
            await load(group: group, service: service)
            self.message = message
        } else {
            // A multi-property update can partially succeed. Never keep a stale draft.
            let failure = errorMessage
            await load(group: group, service: service)
            errorMessage = failure
        }
    }
}

struct NativeConfigurationEditor: View {
    @EnvironmentObject private var environment: AppEnvironment
    let group: String
    @StateObject private var model = NativeConfigurationModel()
    @State private var confirmSave = false
    @State private var instance: ConfigurationInstance?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isLoading { ProgressView("正在读取设备配置…") }
            if let error = model.errorMessage { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if let message = model.message { Text(message).foregroundStyle(.secondary) }
            if !model.instances.isEmpty {
                Text("选择配置实例")
                ForEach(model.instances, id: \.self) { item in
                    Button(item) { instance = ConfigurationInstance(id: item) }
                }
            }
            ForEach(model.attributes) { attribute in
                HStack(alignment: .firstTextBaseline) {
                    Text(ConfigurationLabels.label(attribute.key))
                        .frame(width: 220, alignment: .leading)
                        .help(attribute.key)
                    if attribute.isReadOnly {
                        Text(attribute.value.isEmpty ? "—" : attribute.value).textSelection(.enabled)
                        Spacer()
                        Text("只读").foregroundStyle(.secondary)
                    } else if attribute.isSecret {
                        SecureField("留空表示不修改", text: binding(attribute.key)).textFieldStyle(.roundedBorder)
                    } else if !attribute.choices.isEmpty {
                        Picker("", selection: binding(attribute.key)) {
                            ForEach(attribute.choices, id: \.self) { Text(ConfigurationLabels.label($0)).tag($0) }
                        }.labelsHidden()
                    } else {
                        TextField(attribute.key, text: binding(attribute.key)).textFieldStyle(.roundedBorder)
                    }
                }
            }
            if !model.attributes.isEmpty {
                HStack {
                    Button("保存更改") { confirmSave = true }
                        .disabled(model.changes.isEmpty || model.isLoading || model.loadedGroup != group)
                    Button("重新读取") { Task { await load() } }.disabled(model.isLoading)
                }
            } else if model.hasLoaded && !model.isLoading && model.instances.isEmpty && model.errorMessage == nil {
                Text("设备未返回可用属性。").foregroundStyle(.secondary)
            }
            if let updated = model.lastUpdated { Text("来源：RACADM · \(updated.formatted())").font(.caption).foregroundStyle(.secondary) }
        }
        .task(id: group) { await load() }
        .confirmationDialog("保存设备配置？", isPresented: $confirmSave, titleVisibility: .visible) {
            Button("保存", role: .destructive) {
                guard let service = environment.service else { return }
                Task { await model.save(group: group, service: service) }
            }
        } message: {
            Text("将修改 \(group) 中的 \(model.changes.count) 项属性。网络或服务更改可能使连接中断；请保留新地址以便重新连接。安全、启动和用户设置可能影响访问或主机运行。")
        }
        .sheet(item: $instance) { item in
            VStack(alignment: .leading, spacing: 16) {
                HStack { Text(item.id).font(.headline); Spacer(); Button("完成") { instance = nil } }
                ScrollView { NativeConfigurationEditor(group: item.id).padding() }
            }.padding().frame(minWidth: 650, minHeight: 480)
        }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { model.values[key] ?? "" }, set: { model.values[key] = $0 })
    }
    private func load() async {
        guard let service = environment.service else { return }
        await model.load(group: group, service: service)
    }
}

private struct ConfigurationInstance: Identifiable { let id: String }

enum ConfigurationLabels {
    static func label(_ key: String) -> String {
        ["Enable":"启用", "Enabled":"已启用", "Disabled":"已禁用", "Yes":"是", "No":"否",
         "Address":"收件人地址", "CustomMsg":"自定义消息", "DestAddr":"目标地址", "SNMPv3Username":"SNMP v3 用户名",
         "SNMPv3UserID":"SNMP v3 用户 ID", "SMTPPort":"SMTP 端口", "SMTPServerIPAddress":"SMTP 服务器地址",
         "AgentCommunity":"团体字符串", "AgentEnable":"SNMP 服务", "AlertPort":"陷阱端口", "DiscoveryPort":"发现端口",
         "SNMPProtocol":"SNMP 协议", "TrapFormat":"陷阱格式", "Port":"端口", "Server1":"服务器 1", "Server2":"服务器 2",
         "Server3":"服务器 3", "SysLogEnable":"远程系统日志", "PowerLogEnable":"功耗日志", "PowerLogInterval":"功耗日志间隔",
         "DeliveryRetryAttempts":"最大重试次数", "DeliveryRetryIntervalInSeconds":"重试间隔（秒）",
         "IgnoreCertificateErrors":"忽略证书错误"][key] ?? key
    }
}
