// SPDX-License-Identifier: Apache-2.0
//
//  LogsView.swift
//  RackPilot
//
//  System Event Log and Lifecycle Log: severity/type/keyword/date filtering,
//  paging, detail inspection, CSV export and (confirmed) log clearing.
//

import SwiftUI

enum LogKind: String, CaseIterable, Identifiable {
    case sel
    case lifecycle

    var id: String { rawValue }

    var title: String { self == .sel ? "系统事件日志 (SEL)" : "Lifecycle 日志" }

    var servicePath: String { self == .sel ? iDRACPath.selLogService : iDRACPath.lcLogService }
    var entriesPath: String { self == .sel ? iDRACPath.selEntries : iDRACPath.lcEntries }
}

@MainActor
final class LogsViewModel: FeatureViewModel {
    @Published var kind: LogKind = .sel
    @Published var service: RedfishResource?
    @Published var entries: [LogEntry] = []
    @Published var searchText = ""
    @Published var severityFilter = "全部"
    @Published var typeFilter = "全部"
    @Published var startDate: Date?
    @Published var endDate: Date?
    @Published var pageSize = 50
    @Published var page = 0
    @Published var selectedID: String?
    @Published var actionMessage: String?

    func load(service: iDRACService) async {
        await perform {
            self.service = try? await service.logService(self.kind.servicePath)
            self.entries = try await service.logEntries(entriesPath: self.kind.entriesPath)
            self.page = 0
        }
    }

    var severities: [String] {
        ["全部"] + Array(Set(entries.compactMap(\.severity))).sorted()
    }

    var types: [String] {
        ["全部"] + Array(Set(entries.compactMap(\.entryType))).sorted()
    }

    var filtered: [LogEntry] {
        entries.filter { entry in
            if severityFilter != "全部", entry.severity != severityFilter { return false }
            if typeFilter != "全部", entry.entryType != typeFilter { return false }
            if !searchText.isEmpty {
                let haystack = "\(entry.message) \(entry.messageID ?? "") \(entry.id)"
                if !haystack.localizedCaseInsensitiveContains(searchText) { return false }
            }
            if let startDate, let created = entry.created, created < startDate { return false }
            if let endDate, let created = entry.created, created > endDate { return false }
            return true
        }
        .sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
    }

    var pageCount: Int { max(1, Int(ceil(Double(filtered.count) / Double(pageSize)))) }

    var pageEntries: [LogEntry] {
        let start = page * pageSize
        guard start < filtered.count else { return [] }
        return Array(filtered[start ..< min(start + pageSize, filtered.count)])
    }

    var selectedEntry: LogEntry? {
        guard let selectedID else { return nil }
        return filtered.first { $0.id == selectedID } ?? entries.first { $0.id == selectedID }
    }

    func clear(service: iDRACService) async {
        let ok = await performAction {
            try await service.clearLog(servicePath: self.kind.servicePath)
            try await Task.sleep(nanoseconds: 2_000_000_000)
            self.entries = try await service.logEntries(entriesPath: self.kind.entriesPath)
        }
        actionMessage = ok ? "日志已清除。" : nil
    }

    func exportCSV() -> String {
        var lines = ["id,created,severity,type,messageId,message"]
        for entry in filtered {
            let fields = [
                entry.id,
                entry.createdRaw ?? "",
                entry.severity ?? "",
                entry.entryType ?? "",
                entry.messageID ?? "",
                entry.message,
            ].map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }
}

struct LogsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = LogsViewModel()
    @State private var showClearConfirmation = false
    @State private var exportDocument: ExportDocument?

    var body: some View {
        FeatureScaffold(
            title: "日志",
            subtitle: "\(model.filtered.count) / \(model.entries.count) 条",
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: !model.entries.isEmpty || model.service != nil,
            refresh: { await reload() },
            toolbar: AnyView(
                HStack(spacing: 8) {
                    Picker("日志", selection: $model.kind) {
                        ForEach(LogKind.allCases) { kind in Text(kind.title).tag(kind) }
                    }
                    .frame(width: 220)
                    .onChange(of: model.kind) { _, _ in Task { await reload() } }

                    Button("导出 CSV") { exportDocument = ExportDocument(text: model.exportCSV()) }
                    Button("清除日志", role: .destructive) { showClearConfirmation = true }
                }
            )
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if let message = model.actionMessage {
                    Label(message, systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
                if let service = model.service {
                    SectionCard(title: "日志服务", systemImage: "info.circle") {
                        VStack(alignment: .leading, spacing: 0) {
                            KeyValueRow(key: "名称", value: service.json.string(at: "Name"))
                            KeyValueRow(key: "最大记录数", value: service.json.string(at: "MaxNumberOfRecords"))
                            KeyValueRow(key: "覆盖策略", value: service.json.string(at: "OverWritePolicy"))
                            KeyValueRow(key: "服务时间", value: service.json.string(at: "DateTime"))
                        }
                    }
                }
                filters
                table
                pager
            }
        }
        .task {
            model.reloadHandler = { [weak model] in await model?.load(service: environment.service!) }
            await reload()
        }
        .sheet(isPresented: $showClearConfirmation) {
            DestructiveConfirmation(
                title: "确认清除日志",
                message: "将清空 \(model.kind.title) 的全部记录，操作不可撤销。",
                confirmTitle: "清除",
                onConfirm: {
                    showClearConfirmation = false
                    Task { await model.clear(service: environment.service!) }
                },
                onCancel: { showClearConfirmation = false }
            )
        }
        .sheet(item: $exportDocument) { document in
            ExportSheet(document: document, suggestedName: "rackpilot-\(model.kind.rawValue).csv")
        }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }

    private var filters: some View {
        HStack(spacing: 10) {
            TextField("关键词", text: $model.searchText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
            Picker("严重性", selection: $model.severityFilter) {
                ForEach(model.severities, id: \.self) { Text($0).tag($0) }
            }
            .frame(width: 150)
            Picker("类型", selection: $model.typeFilter) {
                ForEach(model.types, id: \.self) { Text($0).tag($0) }
            }
            .frame(width: 150)
            DatePicker("起始", selection: Binding(
                get: { model.startDate ?? Date.distantPast },
                set: { model.startDate = $0 == Date.distantPast ? nil : $0 }
            ), displayedComponents: .date)
            .frame(width: 190)
            Button("重置筛选") {
                model.searchText = ""
                model.severityFilter = "全部"
                model.typeFilter = "全部"
                model.startDate = nil
                model.endDate = nil
                model.page = 0
            }
        }
    }

    private var table: some View {
        Table(model.pageEntries, selection: $model.selectedID) {
            TableColumn("时间") { entry in
                Text(Format.rawDate(entry.createdRaw))
                    .monospacedDigit()
            }
            .width(min: 150, ideal: 180)
            TableColumn("严重性") { entry in
                Text(entry.severity ?? "—")
            }
            .width(min: 80, ideal: 100)
            TableColumn("类型") { entry in
                Text(entry.entryType ?? "—")
            }
            .width(min: 80, ideal: 100)
            TableColumn("消息") { entry in
                Text(entry.message)
                    .textSelection(.enabled)
            }
        }
        .frame(minHeight: 380)
    }

    private var pager: some View {
        HStack {
            Button("上一页") { model.page = max(0, model.page - 1) }
                .disabled(model.page == 0)
            Text("第 \(model.page + 1) / \(model.pageCount) 页")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("下一页") { model.page = min(model.pageCount - 1, model.page + 1) }
                .disabled(model.page >= model.pageCount - 1)
            Spacer()
            if let selected = model.selectedEntry {
                SectionCard(title: "日志详情 #\(selected.id)", systemImage: "doc.text.magnifyingglass") {
                    JSONDetailList(json: selected.raw, includeOData: true)
                }
                .frame(maxWidth: 520)
            }
        }
    }
}

/// Simple text export document + save panel.
struct ExportDocument: Identifiable {
    let id = UUID()
    var text: String
}

struct ExportSheet: View {
    var document: ExportDocument
    var suggestedName: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("导出 \(suggestedName)")
                .font(.headline)
            ScrollView {
                Text(document.text.prefix(4000))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 260)
            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                Button("保存到…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = suggestedName
                    if panel.runModal() == .OK, let url = panel.url {
                        try? document.text.write(to: url, atomically: true, encoding: .utf8)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620)
    }
}
