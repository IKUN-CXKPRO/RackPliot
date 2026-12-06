// SPDX-License-Identifier: Apache-2.0

import SwiftUI

struct SMTPSettingsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var settings = SMTPSettings()
    @State private var loading = false
    @State private var loaded = false
    @State private var error: String?
    @State private var message: String?
    @State private var confirm = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if loading { ProgressView("正在读取 SMTP 配置…") }
            if let error { Text(error).foregroundStyle(.red) }
            if let message { Text(message).foregroundStyle(.secondary) }
            TextField("SMTP 地址或 DNS 名称", text: $settings.address)
            TextField("SMTP 端口", value: $settings.port, format: .number)
            Toggle("启用 SMTP 验证", isOn: $settings.authentication)
            TextField("用户名", text: $settings.username).disabled(!settings.authentication)
            SecureField("新密码（留空保留）", text: $settings.password).disabled(!settings.authentication)
            HStack {
                Button("保存 SMTP…") { confirm = true }.disabled(loading || !loaded)
                Button("重新读取") { Task { await load() } }.disabled(loading)
            }
            Text("来源：iDRAC7 Web 私有接口。密码仅存在于内存，不显示设备中已有密码。").font(.caption).foregroundStyle(.secondary)
        }
        .textFieldStyle(.roundedBorder)
        .padding(.vertical)
        .task { await load() }
        .confirmationDialog("保存 SMTP 设置？", isPresented: $confirm, titleVisibility: .visible) {
            Button("保存") { Task { await save() } }
        } message: { Text("将更改设备发送邮件使用的服务器与验证设置。测试邮件需要另行发送。") }
    }
    private func load() async {
        guard let service = environment.service else { return }
        loading = true; error = nil
        do { settings = try await service.smtpWebClient.read(); loaded = true }
        catch { self.error = error.localizedDescription; loaded = false }
        loading = false
    }
    private func save() async {
        guard let service = environment.service else { return }
        loading = true; error = nil; message = nil
        let passwordChanged = !settings.password.isEmpty
        do {
            try await service.smtpWebClient.save(settings)
            message = passwordChanged ? "可读配置已回读验证；新密码需通过邮件测试确认。" : "配置已保存并回读验证。"
        } catch { self.error = "SMTP 保存未完成，部分字段可能已修改。\(error.localizedDescription)" }
        settings.password = ""
        loading = false
    }
}
