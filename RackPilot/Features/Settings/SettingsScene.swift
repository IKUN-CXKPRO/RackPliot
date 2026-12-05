// SPDX-License-Identifier: Apache-2.0
//
//  SettingsScene.swift
//  RackPilot
//
//  Application settings window and the in-window settings page.
//

import SwiftUI

struct SettingsScene: View {
    var body: some View {
        TabView {
            AppSettingsView()
                .tabItem { Label("通用", systemImage: "gearshape") }
            CertificatePinsView()
                .tabItem { Label("证书", systemImage: "lock.shield") }
            AboutView()
                .tabItem { Label("关于", systemImage: "info.circle") }
        }
        .frame(width: 560, height: 420)
    }
}

struct AppSettingsView: View {
    @AppStorage("rackpilot.autoRefreshSeconds") private var autoRefreshSeconds = 0
    @AppStorage("rackpilot.showRawProperties") private var showRawProperties = false

    var body: some View {
        Form {
            Section("刷新") {
                Picker("自动刷新间隔", selection: $autoRefreshSeconds) {
                    Text("关闭").tag(0)
                    Text("15 秒").tag(15)
                    Text("30 秒").tag(30)
                    Text("60 秒").tag(60)
                }
            }
            Section("显示") {
                Toggle("默认展开原始属性", isOn: $showRawProperties)
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}

struct CertificatePinsView: View {
    @State private var pins: [(String, CertificateFingerprint)] = []
    @State private var hostToRevoke: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("已信任的服务器证书")
                .font(.headline)
            if pins.isEmpty {
                Text("尚未信任任何证书。")
                    .foregroundStyle(.secondary)
            } else {
                List {
                    ForEach(pins, id: \.0) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.0)
                                .font(.subheadline.weight(.semibold))
                            Text(entry.1.shortDescription)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                            if entry.1.isExpired {
                                Text("证书已过期")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .contextMenu {
                            Button("撤销信任", role: .destructive) { hostToRevoke = entry.0 }
                        }
                    }
                }
            }
            Text("撤销后下次连接会重新询问是否信任。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .onAppear(perform: load)
        .alert("撤销证书信任", isPresented: Binding(
            get: { hostToRevoke != nil },
            set: { if !$0 { hostToRevoke = nil } }
        )) {
            Button("取消", role: .cancel) { hostToRevoke = nil }
            Button("撤销", role: .destructive) {
                if let host = hostToRevoke {
                    CertificateTrustStore.shared.revoke(host: host)
                    hostToRevoke = nil
                    load()
                }
            }
        }
    }

    private func load() {
        // The store keeps pins in user defaults; enumerate known hosts from profiles.
        let hosts = Set(ConnectionStore().load().map { $0.host.lowercased() })
        pins = hosts.compactMap { host in
            CertificateTrustStore.shared.fingerprint(for: host).map { (host, $0) }
        }
        .sorted { $0.0 < $1.0 }
    }
}

struct AboutView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "server.rack")
                .font(.system(size: 40))
            Text("RackPilot")
                .font(.title2.weight(.semibold))
            Text("Native Server Management for macOS.")
                .foregroundStyle(.secondary)
            Text("版本 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0")")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider().frame(width: 240)
            Text("Apache License 2.0")
                .font(.callout)
            Text("RackPilot 是独立的开源项目，并非 Dell 官方产品，与 Dell 无任何商业合作或授权关系。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
