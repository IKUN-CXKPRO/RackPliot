// SPDX-License-Identifier: Apache-2.0
//
//  BiosView.swift
//  RackPilot
//
//  BIOS attributes (current vs. staged), boot order and the pending-settings
//  workflow. Changes are staged to Bios/Settings and only apply on host reset.
//

import SwiftUI

struct BiosAttributeRow: Identifiable, Hashable {
    var key: String
    var current: String
    var pending: String?
    var id: String { key }
}

@MainActor
final class BiosViewModel: FeatureViewModel {
    @Published var bios: RedfishResource?
    @Published var staged: RedfishResource?
    @Published var bootOptions: [RedfishResource] = []
    @Published var system: RedfishResource?
    @Published var edits: [String: String] = [:]
    @Published var searchText = ""
    @Published var actionMessage: String?

    func load(service: iDRACService) async {
        await perform {
            self.bios = try await service.bios()
            self.staged = try? await service.biosSettings()
            self.bootOptions = (try? await service.bootOptions()) ?? []
            self.system = try? await service.system()
        }
    }

    var attributes: [BiosAttributeRow] {
        guard let current = bios?.json["Attributes"]?.objectValue else { return [] }
        let pending = staged?.json["Attributes"]?.objectValue ?? [:]
        return current
            .map { key, value in
                BiosAttributeRow(key: key, current: value.stringValue ?? "", pending: pending[key]?.stringValue)
            }
            .sorted { $0.key < $1.key }
            .filter { item in
                searchText.isEmpty
                    || item.key.localizedCaseInsensitiveContains(searchText)
                    || item.current.localizedCaseInsensitiveContains(searchText)
            }
    }

    var hasPendingChanges: Bool {
        guard let pending = staged?.json["Attributes"]?.objectValue else { return false }
        return !pending.isEmpty
    }

    func stage(service: iDRACService) async {
        guard !edits.isEmpty else { return }
        let payload = edits.mapValues { $0 }
        let ok = await performAction {
            try await service.stageBIOSAttributes(payload)
            self.edits.removeAll()
            self.staged = try? await service.biosSettings()
        }
        actionMessage = ok ? "已写入待应用设置，服务器重启后生效。" : nil
    }

    /// Writes the one-time boot target; applies on the next host reset.
    func applyBootOverride(target: String, service: iDRACService) async {
        let ok = await performAction {
            try await service.setBootOverride(target: target, enabled: "Once")
            self.system = try? await service.system()
        }
        actionMessage = ok ? "一次性启动目标已设置为 \(target)。" : nil
    }

    func clearStaged(service: iDRACService) async {
        let ok = await performAction {
            // iDRAC7 clears the staged object by deleting the Settings resource.
            _ = try await service.redfish.delete(iDRACPath.biosSettings)
            self.staged = try? await service.biosSettings()
        }
        actionMessage = ok ? "已清除待应用的 BIOS 设置。" : nil
    }
}

struct BiosView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = BiosViewModel()
    @State private var showStageConfirmation = false
    @State private var bootTarget = ""
    @State private var showBootConfirm = false

    var body: some View {
        FeatureScaffold(
            title: "BIOS 与启动",
            subtitle: model.bios?.json.string(at: "AttributeRegistry"),
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: model.bios != nil,
            refresh: { await reload() },
            toolbar: AnyView(
                HStack(spacing: 8) {
                    TextField("搜索属性", text: $model.searchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                    Button("写入待应用设置") { showStageConfirmation = true }
                        .disabled(model.edits.isEmpty)
                    Button("清除待应用设置", role: .destructive) {
                        Task { await model.clearStaged(service: environment.service!) }
                    }
                    .disabled(!model.hasPendingChanges)
                }
            )
        ) {
            VStack(alignment: .leading, spacing: 16) {
                if let message = model.actionMessage {
                    Label(message, systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
                statusSection
                bootSection
                attributeTable
            }
        }
        .task {
            model.reloadHandler = { [weak model] in await model?.load(service: environment.service!) }
            await reload()
        }
        .sheet(isPresented: $showBootConfirm) {
            DestructiveConfirmation(
                title: "确认设置一次性启动",
                message: "将把下一次启动目标设置为 \(bootTarget)，重启后生效。",
                confirmTitle: "设置",
                onConfirm: {
                    showBootConfirm = false
                    let target = bootTarget
                    Task { await model.applyBootOverride(target: target, service: environment.service!) }
                },
                onCancel: { showBootConfirm = false }
            )
        }
        .sheet(isPresented: $showStageConfirmation) {
            DestructiveConfirmation(
                title: "确认写入 BIOS 设置",
                message: "将修改 \(model.edits.count) 项 BIOS 属性。这些设置在服务器下次重启后生效，可能影响启动或硬件行为。",
                confirmTitle: "写入",
                onConfirm: {
                    showStageConfirmation = false
                    Task { await model.stage(service: environment.service!) }
                },
                onCancel: { showStageConfirmation = false }
            )
        }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }

    private var statusSection: some View {
        SectionCard(title: "状态", systemImage: "info.circle") {
            VStack(alignment: .leading, spacing: 0) {
                KeyValueRow(key: "BIOS 版本", value: model.system?.json.string(at: "BiosVersion"))
                KeyValueRow(key: "属性注册表", value: model.bios?.json.string(at: "AttributeRegistry"))
                KeyValueRow(key: "支持的生效时机", value: model.bios?.settings?.supportedApplyTimes.joined(separator: ", "))
                KeyValueRow(key: "待应用设置", value: model.hasPendingChanges ? "有（重启后生效）" : "无")
            }
        }
    }

    private var bootSection: some View {
        SectionCard(title: "启动顺序", systemImage: "list.number") {
            VStack(alignment: .leading, spacing: 4) {
                KeyValueRow(key: "当前顺序", value: model.system?.json["Boot"]?["BootOrder"]?.displayString)
                KeyValueRow(key: "启动模式", value: model.bios?.json["Attributes"]?.string(at: "BootMode"))
                KeyValueRow(key: "一次性启动目标", value: model.system?.json.string(at: "Boot.BootSourceOverrideTarget"))
                if !model.bootOptions.isEmpty {
                    Divider()
                    ForEach(model.bootOptions) { option in
                        KeyValueRow(
                            key: option.json.string(at: "Id") ?? option.id,
                            value: option.json.string(at: "Description") ?? option.json.string(at: "BootOptionEnabled")
                        )
                    }
                }
            }
        }
    }

    private var attributeTable: some View {
        SectionCard(title: "属性（\(model.attributes.count)）", systemImage: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("属性").font(.caption).foregroundStyle(.secondary).frame(width: 280, alignment: .leading)
                    Text("当前值").font(.caption).foregroundStyle(.secondary).frame(width: 160, alignment: .leading)
                    Text("待应用值").font(.caption).foregroundStyle(.secondary).frame(width: 160, alignment: .leading)
                    Text("新值").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                Divider()
                ForEach(Array(model.attributes.enumerated()), id: \.offset) { _, item in
                    HStack {
                        Text(item.key)
                            .font(.system(.callout, design: .monospaced))
                            .frame(width: 280, alignment: .leading)
                        Text(item.current)
                            .frame(width: 160, alignment: .leading)
                        Text(item.pending ?? "—")
                            .foregroundStyle(item.pending == nil ? Color.secondary : Color.orange)
                            .frame(width: 160, alignment: .leading)
                        TextField(
                            "保持不变",
                            text: Binding(
                                get: { model.edits[item.key] ?? "" },
                                set: { newValue in
                                    if newValue.isEmpty {
                                        model.edits.removeValue(forKey: item.key)
                                    } else {
                                        model.edits[item.key] = newValue
                                    }
                                }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                        Spacer()
                    }
                    .padding(.vertical, 3)
                    Divider()
                }
            }
        }
    }
}
