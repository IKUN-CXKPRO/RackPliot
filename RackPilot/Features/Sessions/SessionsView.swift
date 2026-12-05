// SPDX-License-Identifier: Apache-2.0
//
//  SessionsView.swift
//  RackPilot
//
//  Lists the sessions currently open on the iDRAC and lets the user release them.
//
//  iDRAC7 allows only a handful of sessions. When the cap is reached every login
//  fails with `RAC0218: maximum number of user sessions has been reached`, which
//  makes the whole app unusable. This page is the way out without resetting iDRAC.
//

import SwiftUI

struct SessionsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    /// `@StateObject`, not `@State`: only a state object forwards the service's
    /// `objectWillChange`, which is what makes the list update after a refresh.
    @StateObject private var manager = SessionManagementService()
    @State private var pendingRelease: RemoteSession?
    @State private var showReleaseOthers = false

    var body: some View {
        Group {
            if environment.isConnected {
                content(manager: manager)
            } else {
                EmptyStateView(
                    title: "尚未连接",
                    message: "请先连接到 iDRAC。",
                    systemImage: "person.badge.key"
                )
            }
        }
        .task(id: environment.selectedProfileID) {
            guard let service = environment.service else { return }
            manager.attach(service)
            await manager.refresh()
            // Sessions change while the page is open (a new SSH channel, a browser tab
            // closing), so keep the list current instead of showing a stale snapshot.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { break }
                await manager.refresh()
            }
        }
    }

    @ViewBuilder
    private func content(manager: SessionManagementService) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            header(manager: manager)

            if let error = manager.lastError {
                BannerView(message: error, kind: .error)
            }
            if let result = manager.lastActionResult {
                BannerView(message: result, kind: .success)
            }

            if manager.sessions.isEmpty {
                EmptyStateView(
                    title: "没有活动会话",
                    message: "iDRAC 当前没有打开的会话。",
                    systemImage: "checkmark.circle"
                )
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                sessionTable(manager: manager)
            }

            footnote
        }
        .padding()
        .navigationTitle("会话管理")
        .toolbar {
            ToolbarItemGroup {
                Button {
                    Task { await manager.refresh() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(manager.isLoading)

                Button(role: .destructive) {
                    Task { await manager.releaseOwned() }
                } label: {
                    Label("释放 RackPilot 会话", systemImage: "trash")
                }
                .disabled(manager.isLoading || !manager.sessions.contains(where: \.ownedByApp))

                Button(role: .destructive) {
                    showReleaseOthers = true
                } label: {
                    Label("关闭其他会话", systemImage: "person.badge.minus")
                }
                .disabled(manager.isLoading || !manager.sessions.contains(where: { !$0.ownedByApp }))
            }
        }
        .confirmationDialog(
            "关闭其他所有会话",
            isPresented: $showReleaseOthers
        ) {
            Button("关闭其他会话", role: .destructive) {
                Task { await manager.releaseOthers() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将登出所有非 RackPilot 的会话（例如浏览器中打开的 iDRAC 页面）。RackPilot 自己的 Redfish 与 SSH 通道会保留。")
        }
        .confirmationDialog(
            "释放会话",
            isPresented: Binding(
                get: { pendingRelease != nil },
                set: { if !$0 { pendingRelease = nil } }
            ),
            presenting: pendingRelease
        ) { session in
            Button("释放 \(session.remoteID)", role: .destructive) {
                Task { await manager.release(session) }
                pendingRelease = nil
            }
            Button("取消", role: .cancel) { pendingRelease = nil }
        } message: { session in
            Text(session.ownedByApp
                 ? "该会话由 RackPilot 创建，可以安全释放。"
                 : "该会话不属于 RackPilot（\(session.userName)）。释放后使用它的其他客户端会被登出。")
        }
    }

    private func header(manager: SessionManagementService) -> some View {
        SectionCard(title: "iDRAC 会话", systemImage: "person.2.badge.key") {
            VStack(alignment: .leading, spacing: 8) {
                KeyValueRow(key: "活动会话数", value: String(manager.sessions.count))
                KeyValueRow(
                    key: "RackPilot 创建",
                    value: String(manager.sessions.filter(\.ownedByApp).count)
                )
                if let status = environment.channelStatus {
                    KeyValueRow(key: "已预留通道", value: status)
                }
                KeyValueRow(key: "诊断", value: manager.diagnostic)
                if manager.isLoading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func sessionTable(manager: SessionManagementService) -> some View {
        Table(manager.sessions) {
            TableColumn("会话 ID") { session in
                Text(session.remoteID).monospaced()
            }
            TableColumn("来源") { session in
                Text(session.source.rawValue)
            }
            TableColumn("用户") { session in
                Text(session.userName.isEmpty ? "—" : session.userName)
            }
            TableColumn("地址") { session in
                Text(session.clientAddress.isEmpty ? "—" : session.clientAddress)
            }
            TableColumn("创建时间") { session in
                Text(Format.relative(session.created))
            }
            TableColumn("归属") { session in
                Text(session.ownedByApp ? "RackPilot" : "其他客户端")
                    .foregroundStyle(session.ownedByApp ? Color.green : Color.secondary)
            }
            TableColumn("操作") { session in
                Button("释放", role: .destructive) { pendingRelease = session }
                    .controlSize(.small)
            }
        }
        .frame(minHeight: 260)
    }

    private var footnote: some View {
        Text("""
        iDRAC7 同时允许的会话数量有限，SSH 与 GUI 会话还各有独立限额。达到上限后所有登录都会失败并提示 RAC0218，\
        甚至无法再打开 SSH。列表合并了 Redfish 会话与 racadm getssninfo 的 SSH/GUI 会话；\
        RackPilot 只会批量释放自己创建的会话，其他客户端的会话需要确认后释放。
        """)
        .font(.caption)
        .foregroundStyle(.secondary)
    }


}
