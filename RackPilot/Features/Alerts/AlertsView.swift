// SPDX-License-Identifier: Apache-2.0
//
//  AlertsView.swift
//  RackPilot
//
//  Event service, subscriptions and test events. Alert destinations that iDRAC7
//  only exposes outside Redfish are listed explicitly as unavailable rather than
//  silently omitted.
//

import SwiftUI

@MainActor
final class AlertsViewModel: FeatureViewModel {
    @Published var eventService: RedfishResource?
    @Published var subscriptions: [RedfishResource] = []
    @Published var destination = ""
    @Published var actionMessage: String?

    func load(service: iDRACService) async {
        await perform {
            self.eventService = try await service.eventService()
            self.subscriptions = (try? await service.eventSubscriptions()) ?? []
        }
    }

    func sendTestEvent(service: iDRACService) async {
        let ok = await performAction {
            try await service.submitTestEvent(destination: self.destination)
        }
        actionMessage = ok ? "测试事件已提交。" : nil
    }
}

struct AlertsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = AlertsViewModel()

    var body: some View {
        FeatureScaffold(
            title: "告警",
            subtitle: "事件服务与订阅",
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: model.eventService != nil,
            refresh: { await reload() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                if let message = model.actionMessage {
                    Label(message, systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
                serviceSection
                subscriptionsSection
                testEventSection
                unavailableSection
            }
        }
        .task {
            model.reloadHandler = { [weak model] in await model?.load(service: environment.service!) }
            await reload()
        }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }

    private var serviceSection: some View {
        SectionCard(title: "事件服务", systemImage: "bell") {
            if let service = model.eventService {
                VStack(alignment: .leading, spacing: 0) {
                    KeyValueRow(key: "服务启用", value: service.json.string(at: "ServiceEnabled"))
                    KeyValueRow(key: "可订阅事件类型", value: service.json["EventTypesForSubscription"]?.displayString)
                    KeyValueRow(key: "重试次数", value: service.json.string(at: "DeliveryRetryAttempts"))
                    KeyValueRow(key: "重试间隔 (秒)", value: service.json.string(at: "DeliveryRetryIntervalSeconds"))
                }
            }
        }
    }

    private var subscriptionsSection: some View {
        SectionCard(title: "订阅（\(model.subscriptions.count)）", systemImage: "envelope") {
            if model.subscriptions.isEmpty {
                Text("当前没有事件订阅。")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.subscriptions) { item in
                        KeyValueRow(
                            key: item.json.string(at: "Id") ?? item.id,
                            value: "\(item.json.string(at: "Destination").orDash) · \(item.json["EventTypes"]?.displayString.orDash ?? "—")"
                        )
                        Divider()
                    }
                }
            }
        }
    }

    private var testEventSection: some View {
        SectionCard(title: "发送测试事件", systemImage: "paperplane") {
            HStack {
                TextField("目标地址（Destination URI）", text: $model.destination)
                    .textFieldStyle(.roundedBorder)
                Button("发送") {
                    Task { await model.sendTestEvent(service: environment.service!) }
                }
                .disabled(model.destination.isEmpty)
            }
        }
    }

    private var unavailableSection: some View {
        SectionCard(title: "当前固件未通过 Redfish 暴露的告警配置", systemImage: "exclamationmark.triangle") {
            VStack(alignment: .leading, spacing: 6) {
                Text("以下功能在 iDRAC7 2.65.65.65 的 Redfish 1.4 接口中不存在对应资源，需通过 RACADM 或 WS-Man 配置，详见 docs/FEATURE-PARITY.md：")
                    .foregroundStyle(.secondary)
                ForEach([
                    "SMTP 邮件告警服务器与收件人",
                    "SNMP Trap 目标与团体字",
                    "告警类别与严重性过滤器",
                    "自动系统恢复策略（ASR）",
                ], id: \.self) { item in
                    Label(item, systemImage: "xmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
