// SPDX-License-Identifier: Apache-2.0
//
//  CommonViews.swift
//  RackPilot
//
//  Shared building blocks used by every feature page. Keeping them in one place
//  keeps the feature views declarative and consistent with the HIG.
//

import SwiftUI

// MARK: - Health badge

struct HealthBadge: View {
    var state: HealthState
    var text: String?

    var body: some View {
        Label(text ?? state.label, systemImage: icon)
            .labelStyle(.titleAndIcon)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(background, in: Capsule())
            .foregroundStyle(foreground)
            .accessibilityLabel("健康状态：\(text ?? state.label)")
    }

    private var icon: String {
        switch state {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .critical: return "xmark.octagon.fill"
        case .unknown: return "questionmark.circle"
        }
    }

    private var background: Color {
        switch state {
        case .ok: return .green.opacity(0.16)
        case .warning: return .orange.opacity(0.18)
        case .critical: return .red.opacity(0.18)
        case .unknown: return .secondary.opacity(0.14)
        }
    }

    private var foreground: Color {
        switch state {
        case .ok: return .green
        case .warning: return .orange
        case .critical: return .red
        case .unknown: return .secondary
        }
    }
}

// MARK: - Key/value row

struct KeyValueRow: View {
    var key: String
    var value: String?
    var monospaced: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(key)
                .foregroundStyle(.secondary)
                .frame(width: 190, alignment: .leading)
            Text(value ?? "—")
                .textSelection(.enabled)
                .font(monospaced ? .system(.body, design: .monospaced) : .body)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }
}

/// Renders every non-OData property of a JSON object.
struct JSONDetailList: View {
    var json: JSONValue
    var includeOData: Bool = false

    var body: some View {
        let pairs = json.displayPairs(includeOData: includeOData)
        if pairs.isEmpty {
            Text("没有可显示的字段。")
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(pairs, id: \.0) { pair in
                    KeyValueRow(key: pair.0, value: pair.1)
                    Divider()
                }
            }
        }
    }
}

// MARK: - Cards & sections

/// Inline status banner used for action results and errors.
struct BannerView: View {
    enum Kind {
        case info
        case success
        case error

        var systemImage: String {
            switch self {
            case .info: return "info.circle"
            case .success: return "checkmark.circle"
            case .error: return "exclamationmark.triangle"
            }
        }

        var tint: Color {
            switch self {
            case .info: return .accentColor
            case .success: return .green
            case .error: return .red
            }
        }
    }

    var message: String
    var kind: Kind = .info

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: kind.systemImage)
                .foregroundStyle(kind.tint)
            Text(message)
                .font(.callout)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(kind.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct SectionCard<Content: View>: View {
    var title: String
    var systemImage: String?
    var accessory: AnyView?
    @ViewBuilder var content: Content

    init(
        title: String,
        systemImage: String? = nil,
        accessory: AnyView? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.accessory = accessory
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.headline)
                Spacer()
                if let accessory { accessory }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - States

struct LoadingStateView: View {
    var message: String = "正在读取设备数据…"

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(message)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ErrorStateView: View {
    var message: String
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text(message)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            if let retry {
                Button("重试", action: retry)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct EmptyStateView: View {
    var title: String
    var message: String?
    var systemImage: String = "tray"

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            if let message {
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Explicitly states where the data came from and when it was read.
struct DataSourceFooter: View {
    var source: String
    var updated: Date?
    var note: String?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .foregroundStyle(.secondary)
            Text("数据来源：\(source)")
            if let updated {
                Text("· 更新于 \(updated.formatted(date: .omitted, time: .standard))")
            }
            if let note {
                Text("· \(note)")
            }
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.top, 4)
    }
}

// MARK: - Generic table

/// Table over a list of Redfish resources. Columns are rendered as a single
/// "fields" column because SwiftUI's TableColumnBuilder cannot be built
/// dynamically; every configured key path is still shown and selectable.
struct ResourceTable: View {
    var resources: [RedfishResource]
    var columns: [(title: String, keyPath: String)]
    var showsHealth: Bool = true

    var body: some View {
        Table(resources) {
            TableColumn("名称") { resource in
                VStack(alignment: .leading, spacing: 2) {
                    Text(resource.name ?? resource.id)
                    Text(resource.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            TableColumn("字段") { resource in
                Text(fields(for: resource))
                    .textSelection(.enabled)
                    .lineLimit(3)
            }
            TableColumn("健康") { resource in
                HealthBadge(state: showsHealth ? resource.health : .unknown)
            }
        }
    }

    private func fields(for resource: RedfishResource) -> String {
        let pairs = columns.compactMap { column -> String? in
            guard let value = resource.json.string(at: column.keyPath), !value.isEmpty else { return nil }
            return "\(column.title): \(value)"
        }
        return pairs.isEmpty ? "—" : pairs.joined(separator: " · ")
    }
}

// MARK: - Confirmation

/// Reusable destructive-action confirmation sheet content.
struct DestructiveConfirmation: View {
    var title: String
    var message: String
    var confirmTitle: String
    var onConfirm: () -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消", role: .cancel, action: onCancel)
                Button(confirmTitle, role: .destructive, action: onConfirm)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
