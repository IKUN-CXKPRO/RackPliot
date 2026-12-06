// SPDX-License-Identifier: Apache-2.0

import SwiftUI

struct RedfishSubscriptionsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var subscriptions: [RedfishResource] = []
    @State private var error: String?
    @State private var loading = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Redfish 事件订阅").font(.headline)
            if loading { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
            if !loading && error == nil && subscriptions.isEmpty { Text("当前没有订阅。").foregroundStyle(.secondary) }
            ForEach(subscriptions) { item in
                KeyValueRow(key: item.json.string(at: "Id") ?? item.id,
                    value: "\(item.json.string(at: "Destination") ?? "—") · \(item.json["EventTypes"]?.displayString ?? "—")")
            }
        }.task {
            guard let service = environment.service else { return }
            loading = true
            do { subscriptions = try await service.eventSubscriptions() }
            catch { self.error = error.localizedDescription }
            loading = false
        }
    }
}
