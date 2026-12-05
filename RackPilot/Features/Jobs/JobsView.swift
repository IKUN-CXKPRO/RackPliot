// SPDX-License-Identifier: Apache-2.0
//
//  JobsView.swift
//  RackPilot
//
//  Redfish task queue: state, progress, timing, error details and deletion.
//

import SwiftUI

@MainActor
final class JobsViewModel: FeatureViewModel {
    @Published var tasks: [RedfishResource] = []
    @Published var selected: RedfishResource?
    @Published var actionMessage: String?

    func load(service: iDRACService) async {
        await perform {
            self.tasks = try await service.tasks()
        }
    }

    func delete(path: String, service: iDRACService) async {
        let ok = await performAction {
            try await service.deleteTask(path: path)
            self.tasks = try await service.tasks()
        }
        actionMessage = ok ? "任务已删除。" : nil
    }
}

struct JobsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = JobsViewModel()
    @State private var pendingDelete: RedfishResource?

    var body: some View {
        FeatureScaffold(
            title: "作业队列",
            subtitle: "\(model.tasks.count) 个任务",
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: true,
            refresh: { await reload() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                if let message = model.actionMessage {
                    Label(message, systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
                if model.tasks.isEmpty {
                    EmptyStateView(title: "队列为空", message: "当前没有正在运行或排队的任务。", systemImage: "checklist")
                        .frame(minHeight: 200)
                } else {
                    Table(model.tasks, selection: Binding(
                        get: { model.selected?.path },
                        set: { path in model.selected = model.tasks.first { $0.path == path } }
                    )) {
                        TableColumn("ID") { item in
                            Text(item.json.string(at: "Id") ?? item.id)
                        }
                        TableColumn("名称") { item in
                            Text(item.json.string(at: "Name") ?? "—")
                        }
                        TableColumn("状态") { item in
                            Text(item.json.string(at: "TaskState") ?? item.json.string(at: "TaskStatus") ?? "—")
                        }
                        TableColumn("进度") { item in
                            if let percent = item.json.double(at: "PercentComplete") {
                                ProgressView(value: percent, total: 100) {
                                    Text("\(Int(percent))%")
                                }
                            } else {
                                Text("—")
                            }
                        }
                        TableColumn("创建时间") { item in
                            Text(Format.rawDate(item.json.string(at: "StartTime") ?? item.json.string(at: "Created")))
                        }
                    }
                    .frame(minHeight: 320)

                    if let selected = model.selected {
                        SectionCard(title: "任务详情", systemImage: "doc.text.magnifyingglass") {
                            VStack(alignment: .leading, spacing: 8) {
                                JSONDetailList(json: selected.json, includeOData: true)
                                Button("删除任务", role: .destructive) { pendingDelete = selected }
                            }
                        }
                    }
                }
            }
        }
        .task { await reload() }
        .sheet(item: $pendingDelete) { task in
            DestructiveConfirmation(
                title: "确认删除任务",
                message: "将删除任务 \(task.json.string(at: "Id") ?? task.id)。",
                confirmTitle: "删除",
                onConfirm: {
                    pendingDelete = nil
                    Task { await model.delete(path: task.path, service: environment.service!) }
                },
                onCancel: { pendingDelete = nil }
            )
        }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }
}
