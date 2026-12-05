// SPDX-License-Identifier: Apache-2.0
//
//  FeatureScaffold.swift
//  RackPilot
//
//  Shared page chrome (title, refresh, loading/error/empty handling, data-source
//  footer) and the base view model every feature page derives from.
//

import SwiftUI

@MainActor
class FeatureViewModel: ObservableObject {
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var lastUpdated: Date?
    @Published var hasLoaded = false

    /// Runs a load operation with standard loading/error bookkeeping.
    func perform(_ work: @escaping () async throws -> Void) async {
        isLoading = true
        errorMessage = nil
        do {
            try await work()
            lastUpdated = Date()
            hasLoaded = true
        } catch let error as RackPilotError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    /// Set by the owning view so a successful mutation can refresh the page.
    ///
    /// Previously each call site was expected to reload after `performAction`, and
    /// most did not, which left the UI showing pre-change values after a successful
    /// write. Refreshing centrally makes that impossible to forget.
    var reloadHandler: (() async -> Void)?

    /// Runs a mutating operation and refreshes the page when it succeeds.
    func performAction(_ work: @escaping () async throws -> Void) async -> Bool {
        isLoading = true
        errorMessage = nil
        do {
            try await work()
            isLoading = false
            if let reloadHandler {
                await reloadHandler()
            }
            return true
        } catch let error as RackPilotError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
        return false
    }
}

struct FeatureScaffold<Content: View>: View {
    var title: String
    var subtitle: String?
    var source: String
    var updated: Date?
    var isLoading: Bool
    var errorMessage: String?
    var hasContent: Bool
    var refresh: () async -> Void
    var toolbar: AnyView?
    @ViewBuilder var content: () -> Content

    init(
        title: String,
        subtitle: String? = nil,
        source: String = "Redfish",
        updated: Date? = nil,
        isLoading: Bool,
        errorMessage: String?,
        hasContent: Bool,
        refresh: @escaping () async -> Void,
        toolbar: AnyView? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.source = source
        self.updated = updated
        self.isLoading = isLoading
        self.errorMessage = errorMessage
        self.hasContent = hasContent
        self.refresh = refresh
        self.toolbar = toolbar
        self.content = content
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let errorMessage, !errorMessage.isEmpty {
                    errorBanner(errorMessage)
                }
                if isLoading, !hasContent {
                    LoadingStateView()
                        .frame(minHeight: 220)
                } else if !hasContent, errorMessage == nil {
                    EmptyStateView(title: "暂无数据", message: "点击刷新从设备读取。")
                        .frame(minHeight: 220)
                } else {
                    content()
                }
                DataSourceFooter(source: source, updated: updated)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle ?? "")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title2.weight(.semibold))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let toolbar { toolbar }
            Button {
                Task { await refresh() }
            } label: {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
            }
            .disabled(isLoading)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(12)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Compact metric tile used on the dashboard and sensor pages.
struct MetricTile: View {
    var title: String
    var value: String
    var subtitle: String?
    var systemImage: String?
    var state: HealthState?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let state { HealthBadge(state: state) }
            }
            Text(value)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .frame(minWidth: 150, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Grid of metric tiles.
struct MetricGrid: View {
    var tiles: [MetricTile]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
            ForEach(Array(tiles.enumerated()), id: \.offset) { _, tile in tile }
        }
    }
}
