// SPDX-License-Identifier: Apache-2.0
//
//  VirtualMediaView.swift
//  RackPilot
//
//  Virtual media state, remote image mount and eject. Mounting a local ISO needs
//  a reachable URI, so the UI accepts an HTTP(S)/NFS/CIFS URI and explains the
//  requirement instead of pretending to share local files.
//

import SwiftUI

@MainActor
final class VirtualMediaViewModel: FeatureViewModel {
    @Published var media: [RedfishResource] = []
    @Published var imageURI = ""
    @Published var actionMessage: String?

    func load(service: iDRACService) async {
        await perform {
            self.media = try await service.virtualMedia()
        }
    }

    func insert(into media: RedfishResource, service: iDRACService) async {
        let ok = await performAction {
            try await service.insertMedia(path: media.path, imageURI: self.imageURI)
            try await Task.sleep(nanoseconds: 2_000_000_000)
            self.media = try await service.virtualMedia()
        }
        actionMessage = ok ? "已提交挂载请求。" : nil
    }

    func eject(_ media: RedfishResource, service: iDRACService) async {
        let ok = await performAction {
            try await service.insertMedia(path: media.path, imageURI: "", insert: false)
            try await Task.sleep(nanoseconds: 2_000_000_000)
            self.media = try await service.virtualMedia()
        }
        actionMessage = ok ? "已弹出介质。" : nil
    }
}

struct VirtualMediaView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = VirtualMediaViewModel()

    var body: some View {
        FeatureScaffold(
            title: "虚拟介质",
            subtitle: "挂载与弹出",
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: !model.media.isEmpty,
            refresh: { await reload() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                if let message = model.actionMessage {
                    Label(message, systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
                SectionCard(title: "镜像地址", systemImage: "link") {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("http(s)://、nfs:// 或 cifs:// 镜像 URI", text: $model.imageURI)
                            .textFieldStyle(.roundedBorder)
                        Text("iDRAC 必须能够直接访问该地址。本地文件需要先通过 HTTP/NFS/CIFS 共享，RackPilot 不会自动搭建文件服务器。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(model.media) { item in
                    SectionCard(title: item.json.string(at: "Name") ?? item.id, systemImage: "opticaldisc") {
                        VStack(alignment: .leading, spacing: 6) {
                            KeyValueRow(key: "已插入", value: item.json.string(at: "Inserted"))
                            KeyValueRow(key: "连接方式", value: item.json.string(at: "ConnectedVia"))
                            KeyValueRow(key: "镜像", value: item.json.string(at: "Image"))
                            KeyValueRow(key: "镜像名称", value: item.json.string(at: "ImageName"))
                            KeyValueRow(key: "支持介质", value: item.json["MediaTypes"]?.displayString)
                            KeyValueRow(key: "只读", value: item.json.string(at: "WriteProtected"))
                            HStack {
                                Button("挂载") {
                                    Task { await model.insert(into: item, service: environment.service!) }
                                }
                                .disabled(model.imageURI.isEmpty || item.json.bool(at: "Inserted") == true)
                                Button("弹出") {
                                    Task { await model.eject(item, service: environment.service!) }
                                }
                                .disabled(item.json.bool(at: "Inserted") != true)
                            }
                        }
                    }
                }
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
}
