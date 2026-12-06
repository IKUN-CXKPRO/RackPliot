// SPDX-License-Identifier: Apache-2.0

import SwiftUI

@MainActor
final class AlertsViewModel: FeatureViewModel {
    @Published var policies: [AlertPolicy] = []
    @Published var enabled = false
    @Published var eventService: RedfishResource?
    @Published var subscriptions: [RedfishResource] = []
    @Published var message: String?

    func load(service: iDRACService) async {
        await perform {
            self.enabled = try await service.alertEnabled()
            self.policies = try await service.alertPolicies()
        }
    }
    func save(_ policy: AlertPolicy, service: iDRACService) async -> String? {
        message = nil
        let ok = await performAction { try await service.updateAlertPolicy(policy) }
        let failure = errorMessage
        await load(service: service)
        if ok { message = "事件策略已保存并回读验证。"; return nil }
        errorMessage = failure
        return failure ?? "保存失败，请刷新核对设备状态。"
    }
    func setEnabled(_ enabled: Bool, service: iDRACService) async {
        message = nil
        let ok = await performAction { try await service.setAlertEnabled(enabled) }
        if ok { self.enabled = enabled; message = "警报开关已回读验证。" }
    }
}

struct AlertsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = AlertsViewModel()
    @State private var tab = "policies"
    @State private var category = "all"
    @State private var severity = "all"
    @State private var search = ""
    @State private var selected: AlertPolicy?
    @State private var changeEnabled = false
    @State private var target = "iDRAC.SNMP"
    @State private var testIndex = 1
    @State private var testKind = "email"
    @State private var messageID = ""
    @State private var confirmTest = false
    @State private var testResult: String?

    private var filtered: [AlertPolicy] {
        model.policies.filter {
            (category == "all" || $0.category == category) && (severity == "all" || $0.severity == severity)
                && (search.isEmpty || "\($0.name) \($0.eventID) \($0.descriptor)".localizedCaseInsensitiveContains(search))
                && (tab != "recurrence" || $0.recurrence != nil)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("警报").font(.title2.bold())
                Spacer()
                if model.isLoading { ProgressView().controlSize(.small) }
                Button("刷新") { Task { await load() } }.disabled(model.isLoading)
            }
            if let error = model.errorMessage { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if let message = model.message { Text(message).foregroundStyle(.secondary) }
            Picker("功能", selection: $tab) {
                Text("事件策略").tag("policies")
                Text("SNMP 与邮件").tag("destinations")
                Text("远程系统日志").tag("syslog")
                Text("警报复现").tag("recurrence")
                Text("Redfish 事件").tag("redfish")
                Text("测试").tag("test")
            }.pickerStyle(.segmented)
            switch tab {
            case "policies", "recurrence": policyList
            case "destinations": destinations
            case "syslog": ScrollView { NativeConfigurationEditor(group: "iDRAC.SysLog").padding(.vertical) }
            case "redfish": redfish
            case "test": testSection
            default: EmptyView()
            }
            Spacer(minLength: 0)
            if let updated = model.lastUpdated {
                Text("来源：iDRAC7 RACADM / Web / Redfish · \(updated.formatted())").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .task { await load() }
        .sheet(item: $selected) { policy in
            AlertPolicyEditor(policy: policy) { updated in
                guard let service = environment.service else { return "尚未连接设备。" }
                return await model.save(updated, service: service)
            }
        }
        .confirmationDialog(model.enabled ? "禁用警报？" : "启用警报？", isPresented: $changeEnabled, titleVisibility: .visible) {
            Button("确认") {
                guard let service = environment.service else { return }
                Task { await model.setEnabled(!model.enabled, service: service) }
            }
        } message: { Text("更改后将影响已配置的事件通知和自动响应。请先核对事件策略。") }
        .confirmationDialog("发送警报测试？", isPresented: $confirmTest, titleVisibility: .visible) {
            Button("发送测试", role: .destructive) { Task { await runTest() } }
        } message: { Text("将向配置的目标发送真实通知。消息 ID 测试还可能执行事件策略中的关机或重启动作；请先检查对应策略。") }
    }

    private var policyList: some View {
        VStack(alignment: .leading, spacing: 10) {
            if tab == "policies" {
                HStack {
                    Label(model.enabled ? "警报已启用" : "警报已禁用", systemImage: model.enabled ? "bell.badge" : "bell.slash")
                    Button(model.enabled ? "禁用…" : "启用…") { changeEnabled = true }.disabled(model.isLoading)
                }
            } else { Text("仅设备支持复现的事件可编辑；间隔为 0 时不复现，单位为天。") }
            HStack {
                Picker("类别", selection: $category) {
                    Text("全部").tag("all")
                    ForEach(["system", "storage", "config", "audit", "updates", "worknotes"], id: \.self) { Text(AlertLabels.category($0)).tag($0) }
                }
                Picker("严重性", selection: $severity) {
                    Text("全部").tag("all")
                    ForEach(["info", "warning", "critical"], id: \.self) { Text(AlertLabels.severity($0)).tag($0) }
                }
                TextField("搜索事件或消息类型", text: $search).textFieldStyle(.roundedBorder)
            }
            Table(filtered) {
                TableColumn("类别") { Text(AlertLabels.category($0.category)) }.width(min: 60, ideal: 85, max: 110)
                TableColumn("事件") { policy in
                    Button(policy.name) { selected = policy }.buttonStyle(.link)
                }
                TableColumn("严重性") { Text(AlertLabels.severity($0.severity)) }.width(70)
                TableColumn("通知") { Text($0.notifications.sorted().map(AlertLabels.notification).joined(separator: "、")) }
                TableColumn("操作") { Text(AlertLabels.action($0.action)) }.width(80)
                TableColumn("复现") { Text($0.recurrence.map { "\($0) 天" } ?? "—") }.width(60)
            }.frame(minHeight: 320)
            Text("\(filtered.count) / \(model.policies.count) 条 · 点击事件编辑。筛选只影响显示。").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var destinations: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("配置项目", selection: $target) {
                Text("SNMP 协议、团体字和端口").tag("iDRAC.SNMP")
                ForEach(1...8, id: \.self) { Text("陷阱目标 \($0)").tag("iDRAC.SNMP.Alert.\($0)") }
                ForEach(1...4, id: \.self) { Text("邮件收件人 \($0)").tag("iDRAC.EmailAlert.\($0)") }
                Text("SMTP 服务器与验证").tag("smtp")
            }
            ScrollView {
                if target == "smtp" { SMTPSettingsView() }
                else { NativeConfigurationEditor(group: target).id(target).padding(.vertical) }
            }
        }
    }

    private var redfish: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                NativeConfigurationEditor(group: "iDRAC.RedfishEventing")
                RedfishSubscriptionsView()
            }.padding(.vertical)
        }
    }

    private var testSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("测试类型", selection: $testKind) {
                Text("邮件").tag("email"); Text("SNMP 陷阱").tag("snmp"); Text("事件消息 ID").tag("event")
            }.pickerStyle(.segmented)
            if testKind == "event" { TextField("消息 ID，例如 TMP010", text: $messageID).textFieldStyle(.roundedBorder) }
            else {
                Picker("目标编号", selection: $testIndex) {
                    ForEach(1...(testKind == "email" ? 4 : 8), id: \.self) { Text("\($0)").tag($0) }
                }
            }
            Button("发送测试…") { confirmTest = true }.disabled(model.isLoading || (testKind == "event" && messageID.isEmpty))
            Text("返回成功仅表示控制器接受请求；是否投递成功需在收件箱或陷阱接收端确认。").foregroundStyle(.secondary)
            if let result = testResult { Text(result).textSelection(.enabled) }
        }
        .onChange(of: testKind) { _, _ in testIndex = 1 }
    }

    private func load() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }
    private func runTest() async {
        guard let service = environment.service else { return }
        testResult = nil
        let test: iDRACService.AlertTest = testKind == "email" ? .email(testIndex) : testKind == "snmp" ? .snmp(testIndex) : .event(messageID)
        await model.perform {
            let response = try await service.testAlert(test)
            testResult = response.isEmpty ? "控制器已接受测试请求，目标投递待确认。" : response
        }
    }
}

struct AlertPolicyEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var policy: AlertPolicy
    var save: (AlertPolicy) async -> String?
    @State private var confirm = false
    @State private var saving = false
    @State private var saveError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(policy.name).font(.title2)
            if let saveError { Text(saveError).foregroundStyle(.red) }
            if saving { ProgressView("保存并验证中…") }
            Text("\(policy.descriptor) · Event ID \(policy.eventID)").font(.caption).textSelection(.enabled)
            Picker("事件响应", selection: $policy.action) {
                Text("无操作").tag("none")
                ForEach(policy.permittedActions.filter { $0 != "none" }, id: \.self) { Text(AlertLabels.action($0)).tag($0) }
            }
            Text("通知通道").font(.headline)
            ForEach(policy.permittedNotifications, id: \.self) { channel in
                Toggle(AlertLabels.notification(channel), isOn: Binding(
                    get: { policy.notifications.contains(channel) },
                    set: { if $0 { policy.notifications.insert(channel) } else { policy.notifications.remove(channel) } }
                ))
            }
            if policy.recurrence != nil {
                Stepper("复现间隔：\(policy.recurrence ?? 0) 天（0 = 禁用）", value: Binding(get: { policy.recurrence ?? 0 }, set: { policy.recurrence = $0 }), in: 0...365)
            }
            HStack { Button("取消") { dismiss() }; Spacer(); Button("保存…") { confirm = true } }
        }.padding(24).frame(minWidth: 550).disabled(saving)
        .interactiveDismissDisabled(saving)
        .confirmationDialog("保存事件策略？", isPresented: $confirm, titleVisibility: .visible) {
            Button("保存", role: .destructive) {
                Task {
                    saving = true
                    saveError = await save(policy)
                    saving = false
                    if saveError == nil { dismiss() }
                }
            }
        } message: {
            Text("事件发生时会执行“\(AlertLabels.action(policy.action))”，并发送所选通知。电源响应可能中断服务器运行。")
        }
    }
}

enum AlertLabels {
    static func category(_ value: String) -> String { ["system":"系统运行状况", "storage":"存储", "config":"配置", "audit":"审核", "updates":"更新", "worknotes":"工作记录"][value] ?? value }
    static func severity(_ value: String) -> String { ["info":"信息", "warning":"警告", "critical":"严重"][value] ?? value }
    static func action(_ value: String) -> String { ["none":"无操作", "poweroff":"关机", "powercycle":"关机后再开机", "systemreset":"重新引导"][value] ?? value }
    static func notification(_ value: String) -> String { ["email":"电子邮件", "snmp":"SNMP 陷阱", "ipmi":"IPMI 警报", "remotesyslog":"远程系统日志", "ws-events":"WS 事件", "oslog":"操作系统日志", "redfish-events":"Redfish 事件"][value] ?? value }
}
