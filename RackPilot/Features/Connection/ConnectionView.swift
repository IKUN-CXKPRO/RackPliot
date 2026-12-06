// SPDX-License-Identifier: Apache-2.0
//
//  ConnectionView.swift
//  RackPilot
//
//  Connection management: profile list, credentials, certificate approval and
//  connection state. No server address or password is ever hard-coded.
//

import SwiftUI

struct ConnectionView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var draft = ConnectionProfile()
    @State private var password = ""
    @State private var isEditing = false
    @State private var showDeleteConfirmation = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if !environment.profiles.isEmpty {
                    profileList
                }
                form
                statusSection
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear(perform: loadSelected)
        .onChange(of: environment.selectedProfileID) { _, _ in loadSelected() }
        .alert("删除连接", isPresented: $showDeleteConfirmation) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                if let profile = environment.selectedProfile { environment.delete(profile) }
                draft = ConnectionProfile()
                password = ""
            }
        } message: {
            Text("将删除该连接配置及其保存在 Keychain 中的密码。")
        }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("连接到 iDRAC")
                .font(.title2.weight(.semibold))
            Text("RackPilot 通过 Redfish（优先）、WS-Man 与 IPMI 管理 Dell PowerEdge。当前版本面向 iDRAC7 Enterprise。")
                .foregroundStyle(.secondary)
        }
    }

    private var profileList: some View {
        SectionCard(title: "已保存的连接", systemImage: "bookmark") {
            VStack(spacing: 0) {
                ForEach(environment.profiles) { profile in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.displayName)
                            Text("\(profile.username)@\(profile.host):\(profile.port)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if profile.id == environment.selectedProfileID {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.tint)
                        }
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 6)
                    .onTapGesture {
                        environment.selectedProfileID = profile.id
                        isEditing = false
                    }
                    Divider()
                }
            }
        }
    }

    private var form: some View {
        SectionCard(title: isEditing ? "编辑连接" : "新建连接", systemImage: "server.rack") {
            VStack(alignment: .leading, spacing: 10) {
                TextField("名称（可选）", text: $draft.name)
                TextField("iDRAC 地址", text: $draft.host)
                    .textContentType(.URL)
                // Four independent ports: a forwarded setup publishes each iDRAC service
                // on its own public port, so they cannot be derived from one another.
                Text("端口")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    LabeledNumberField(title: "HTTPS", value: $draft.port)
                    LabeledNumberField(title: "SSH", value: $draft.sshPort)
                    LabeledNumberField(title: "控制台", value: $draft.consolePort)
                    LabeledNumberField(title: "IPMI", value: $draft.ipmiPort)
                }
                Text("默认 443 / 22 / 10203 / 623（IPMI 为 UDP）。端口转发时按实际映射填写。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("用户名", text: $draft.username)
                    .textContentType(.username)
                SecureField("密码", text: $password)
                    .textContentType(.password)
                Toggle("在 Keychain 中记住密码", isOn: $draft.rememberPassword)
                Toggle("优先使用 Redfish 会话认证（X-Auth-Token）", isOn: $draft.preferSessionAuth)
                HStack(spacing: 12) {
                    Button {
                        Task { await connect() }
                    } label: {
                        if case .connecting = environment.state {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("连接")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.host.isEmpty || draft.username.isEmpty || password.isEmpty)

                    Button("保存为新连接") {
                        var copy = draft
                        copy.id = UUID()
                        environment.upsert(copy, password: password)
                        isEditing = false
                    }
                    .disabled(draft.host.isEmpty)

                    if environment.selectedProfile != nil {
                        Button("更新当前连接") {
                            environment.upsert(draft, password: password)
                        }
                        .disabled(draft.host.isEmpty)

                        Button("删除", role: .destructive) {
                            showDeleteConfirmation = true
                        }
                    }
                }
                .padding(.top, 4)
            }
            .textFieldStyle(.roundedBorder)
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        switch environment.state {
        case .failed(let message):
            SectionCard(title: "连接失败", systemImage: "xmark.octagon") {
                Text(message)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        case .awaitingCertificateApproval:
            SectionCard(title: "等待确认证书", systemImage: "lock.shield") {
                Text("请在弹出的窗口中确认服务器证书指纹。")
                    .foregroundStyle(.secondary)
            }
        default:
            EmptyView()
        }
    }

    // MARK: - Actions

    private func loadSelected() {
        guard let profile = environment.selectedProfile else { return }
        draft = profile
        password = environment.storedPassword(for: profile) ?? ""
        isEditing = true
    }

    private func connect() async {
        var profile = draft
        if profile.name.isEmpty { profile.name = profile.host }
        environment.upsert(profile, password: profile.rememberPassword ? password : nil)
        await environment.connect(profile: profile, password: password)
    }
}


/// Small labelled numeric field used for the four service ports.
private struct LabeledNumberField: View {
    let title: String
    @Binding var value: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            TextField(title, value: $value, format: .number)
                .frame(width: 90)
        }
    }
}
