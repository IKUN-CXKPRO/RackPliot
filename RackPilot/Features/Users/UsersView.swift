// SPDX-License-Identifier: Apache-2.0
//
//  UsersView.swift
//  RackPilot
//
//  Local iDRAC accounts, roles and active sessions.
//

import SwiftUI

@MainActor
final class UsersViewModel: FeatureViewModel {
    @Published var accountService: RedfishResource?
    @Published var accounts: [RedfishResource] = []
    @Published var roles: [RedfishResource] = []
    @Published var sessions: [RedfishResource] = []
    @Published var actionMessage: String?

    func load(service: iDRACService) async {
        await perform {
            self.accountService = try? await service.accountService()
            self.accounts = (try? await service.accounts()) ?? []
            self.roles = (try? await service.roles()) ?? []
            self.sessions = (try? await service.sessions()) ?? []
        }
    }

    func create(userName: String, password: String, roleID: String, enabled: Bool, service: iDRACService) async {
        let ok = await performAction {
            try await service.createAccount(userName: userName, password: password, roleID: roleID, enabled: enabled)
            self.accounts = try await service.accounts()
        }
        actionMessage = ok ? "已创建用户 \(userName)。" : nil
    }

    func update(path: String, json: [String: Any], service: iDRACService) async {
        let ok = await performAction {
            try await service.updateAccount(path: path, json: json)
            self.accounts = try await service.accounts()
        }
        actionMessage = ok ? "用户已更新。" : nil
    }

    func changePassword(path: String, newPassword: String, service: iDRACService) async {
        let ok = await performAction {
            try await service.changePassword(path: path, newPassword: newPassword)
        }
        actionMessage = ok ? "密码已更新。" : nil
    }

    func delete(path: String, service: iDRACService) async {
        let ok = await performAction {
            try await service.deleteAccount(path: path)
            self.accounts = try await service.accounts()
        }
        actionMessage = ok ? "用户已删除。" : nil
    }

    func terminateSession(path: String, service: iDRACService) async {
        let ok = await performAction {
            try await service.deleteSession(path: path)
            self.sessions = try await service.sessions()
        }
        actionMessage = ok ? "会话已终止。" : nil
    }
}

struct UsersView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = UsersViewModel()
    @State private var newUserName = ""
    @State private var newPassword = ""
    @State private var newRole = "Administrator"
    @State private var newEnabled = true
    @State private var showCreate = false
    @State private var pendingDelete: RedfishResource?
    @State private var passwordTarget: RedfishResource?
    @State private var passwordDraft = ""

    var body: some View {
        FeatureScaffold(
            title: "用户与安全",
            subtitle: "\(model.accounts.count) 个本地账户",
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: !model.accounts.isEmpty || model.accountService != nil,
            refresh: { await reload() },
            toolbar: AnyView(Button("新建用户") { showCreate = true })
        ) {
            VStack(alignment: .leading, spacing: 16) {
                if let message = model.actionMessage {
                    Label(message, systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
                accountServiceSection
                accountsSection
                rolesSection
                sessionsSection
            }
        }
        .task {
            model.reloadHandler = { [weak model] in await model?.load(service: environment.service!) }
            await reload()
        }
        .sheet(isPresented: $showCreate) {
            VStack(alignment: .leading, spacing: 12) {
                Text("新建用户").font(.headline)
                TextField("用户名", text: $newUserName)
                SecureField("密码", text: $newPassword)
                Picker("角色", selection: $newRole) {
                    ForEach(model.roles) { role in
                        Text(role.json.string(at: "Name") ?? role.id).tag(role.json.string(at: "Id") ?? "")
                    }
                }
                Toggle("启用", isOn: $newEnabled)
                HStack {
                    Spacer()
                    Button("取消") { showCreate = false }
                    Button("创建") {
                        showCreate = false
                        Task {
                            await model.create(
                                userName: newUserName,
                                password: newPassword,
                                roleID: newRole,
                                enabled: newEnabled,
                                service: environment.service!
                            )
                            newUserName = ""
                            newPassword = ""
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(newUserName.isEmpty || newPassword.isEmpty)
                }
            }
            .padding(20)
            .frame(width: 420)
        }
        .sheet(item: $passwordTarget) { account in
            VStack(alignment: .leading, spacing: 12) {
                Text("修改密码：\(account.json.string(at: "UserName") ?? account.id)")
                    .font(.headline)
                SecureField("新密码", text: $passwordDraft)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { passwordTarget = nil }
                    Button("更新") {
                        let target = account
                        passwordTarget = nil
                        Task {
                            await model.changePassword(
                                path: target.path,
                                newPassword: passwordDraft,
                                service: environment.service!
                            )
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(passwordDraft.isEmpty)
                }
            }
            .padding(20)
            .frame(width: 380)
        }
        .sheet(item: $pendingDelete) { account in
            DestructiveConfirmation(
                title: "确认删除用户",
                message: "将删除账户 \(account.json.string(at: "UserName") ?? account.id)，且无法恢复。",
                confirmTitle: "删除",
                onConfirm: {
                    pendingDelete = nil
                    Task { await model.delete(path: account.path, service: environment.service!) }
                },
                onCancel: { pendingDelete = nil }
            )
        }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }

    private var accountServiceSection: some View {
        SectionCard(title: "账户服务", systemImage: "lock") {
            if let service = model.accountService {
                VStack(alignment: .leading, spacing: 0) {
                    KeyValueRow(key: "服务启用", value: service.json.string(at: "ServiceEnabled"))
                    KeyValueRow(key: "认证失败锁定阈值", value: service.json.string(at: "AccountLockoutThreshold"))
                    KeyValueRow(key: "锁定时长 (秒)", value: service.json.string(at: "AccountLockoutDuration"))
                    KeyValueRow(key: "最小密码长度", value: service.json.string(at: "MinPasswordLength"))
                    KeyValueRow(key: "最大密码长度", value: service.json.string(at: "MaxPasswordLength"))
                }
            } else {
                Text("没有 AccountService 数据。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var accountsSection: some View {
        SectionCard(title: "本地账户", systemImage: "person.2") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.accounts) { account in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.json.string(at: "UserName") ?? account.id)
                                .font(.subheadline.weight(.semibold))
                            Text("角色 \(account.json.string(at: "RoleId").orDash) · \(account.json.bool(at: "Enabled") == true ? "启用" : "禁用")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(account.json.bool(at: "Enabled") == true ? "禁用" : "启用") {
                            let enabled = !(account.json.bool(at: "Enabled") ?? false)
                            Task {
                                await model.update(
                                    path: account.path,
                                    json: ["Enabled": enabled],
                                    service: environment.service!
                                )
                            }
                        }
                        .controlSize(.small)
                        Button("修改密码") {
                            passwordTarget = account
                            passwordDraft = ""
                        }
                        .controlSize(.small)
                        Button("删除", role: .destructive) { pendingDelete = account }
                            .controlSize(.small)
                    }
                    .padding(.vertical, 6)
                    Divider()
                }
            }
        }
    }

    private var rolesSection: some View {
        SectionCard(title: "角色", systemImage: "person.badge.shield.checkmark") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.roles) { role in
                    KeyValueRow(
                        key: role.json.string(at: "Name") ?? role.id,
                        value: role.json["AssignedPrivileges"]?.displayString
                    )
                    Divider()
                }
            }
        }
    }

    private var sessionsSection: some View {
        SectionCard(title: "活动会话（\(model.sessions.count)）", systemImage: "bolt.horizontal") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.sessions) { session in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.json.string(at: "UserName") ?? session.id)
                            Text("\(session.json.string(at: "SessionType").orDash) · \(session.json.string(at: "ClientOriginIPAddress").orDash)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("终止", role: .destructive) {
                            Task { await model.terminateSession(path: session.path, service: environment.service!) }
                        }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 6)
                    Divider()
                }
                if model.sessions.isEmpty {
                    Text("没有其他活动会话。")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
