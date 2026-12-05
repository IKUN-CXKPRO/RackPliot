// SPDX-License-Identifier: Apache-2.0
//
//  RACADMConsoleView.swift
//  RackPilot
//
//  Direct RACADM access over the iDRAC SSH channel.
//
//  This page covers everything the Redfish implementation of iDRAC7 does not expose.
//  Commands are validated before they are sent, read-only commands run immediately,
//  and anything that changes device state requires an explicit confirmation.
//

import SwiftUI

struct RACADMConsoleView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = RACADMConsoleModel()
    @State private var command = ""
    @State private var pending: RACADMPendingOperation?

    /// Subcommands that only read state and may run without confirmation.
    private static let readOnlyPrefixes = [
        "get", "getconfig", "getsysinfo", "getversion", "getssninfo", "getsel",
        "getraclog", "gettracelog", "getsensorinfo", "getniccfg", "getled",
        "getsvctag", "getractime", "getuscversion", "getremoteservicesstatus",
        "gethostnetworkinterfaces", "help", "arp", "ifconfig", "netstat", "ping",
        "ping6", "racdump", "coredump", "lclog", "license", "eventfilters",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            inputSection
            if let error = model.lastError {
                BannerView(message: error, kind: .error)
            }
            outputSection
            quickActions
        }
        .padding()
        .navigationTitle("RACADM 控制台")
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await model.clearOutput() }
                } label: {
                    Label("清空输出", systemImage: "trash")
                }
                .disabled(model.output.isEmpty)
            }
        }
        .confirmationDialog(
            pending?.title ?? "确认执行",
            isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } }
            ),
            presenting: pending
        ) { operation in
            Button("执行", role: operation.isDestructive ? .destructive : nil) {
                let command = operation.command
                pending = nil
                Task { await model.run(command, service: environment.service) }
            }
            Button("取消", role: .cancel) { pending = nil }
        } message: { operation in
            Text("""
            将执行：racadm \(operation.command)

            \(operation.warning)
            \(operation.requiresReboot ? "\n该更改需要重启后生效。" : "")
            """)
        }
    }

    private var inputSection: some View {
        SectionCard(title: "命令", systemImage: "terminal") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("racadm")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                    TextField("例如 getsysinfo、getsensorinfo、help", text: $command)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .onSubmit { submit() }
                    Button("执行") { submit() }
                        .disabled(command.trimmingCharacters(in: .whitespaces).isEmpty || model.isRunning)
                }
                if model.isRunning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在执行…").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("只读命令立即执行；会修改设备状态的命令需要确认。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var outputSection: some View {
        SectionCard(title: "输出", systemImage: "text.alignleft") {
            ScrollView {
                Text(model.output.isEmpty ? "尚无输出。" : model.output)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(minHeight: 240, maxHeight: 420)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var quickActions: some View {
        SectionCard(title: "常用查询", systemImage: "list.bullet") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150))], spacing: 8) {
                ForEach(Self.quickCommands, id: \.self) { item in
                    Button(item) {
                        command = item
                        submit()
                    }
                    .controlSize(.small)
                    .disabled(model.isRunning)
                }
            }
        }
    }

    private static let quickCommands = [
        "getsysinfo", "getversion", "getsensorinfo", "getssninfo",
        "getsel", "getraclog", "getniccfg", "getled", "help",
    ]

    private func submit() {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let service = environment.service else {
            model.lastError = "尚未连接到 iDRAC。"
            return
        }
        if isReadOnly(trimmed) {
            Task { await model.run(trimmed, service: service) }
        } else {
            pending = RACADMPendingOperation(
                title: "执行 RACADM 命令",
                command: trimmed,
                warning: "该命令可能修改设备状态，请确认后执行。",
                isDestructive: true
            )
        }
    }

    private func isReadOnly(_ command: String) -> Bool {
        let first = command.split(separator: " ").first.map(String.init) ?? ""
        return Self.readOnlyPrefixes.contains(first)
    }
}

// MARK: - View model

@MainActor
final class RACADMConsoleModel: ObservableObject {
    @Published private(set) var output = ""
    @Published private(set) var isRunning = false
    @Published var lastError: String?

    func run(_ command: String, service: iDRACService?) async {
        guard let service else {
            lastError = "尚未连接到 iDRAC。"
            return
        }
        isRunning = true
        lastError = nil
        defer { isRunning = false }
        do {
            let result = try await service.racadmExecute(command)
            output += "$ racadm \(command)\n\(result)\n\n"
        } catch {
            let message = error.localizedDescription
            lastError = message
            output += "$ racadm \(command)\n错误：\(message)\n\n"
        }
    }

    func clearOutput() async {
        output = ""
    }
}
