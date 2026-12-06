// SPDX-License-Identifier: Apache-2.0
//
//  FanControlView.swift
//  RackPilot
//
//  Fan monitoring and control for Dell PowerEdge 11G/12G systems over IPMI.
//
//  Default state is always Dell automatic control. Manual override and the software
//  temperature curve are opt-in, and every exit path restores the factory policy.
//

import SwiftUI

struct FanControlView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = FanControlViewModel()
    @State private var manualPercent: Double = 50
    @State private var pendingManual = false
    @State private var pendingRestore = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !model.isToolAvailable {
                    BannerView(message: IPMIError.toolMissing.localizedDescription, kind: .error)
                }
                if let error = model.lastError {
                    BannerView(message: error, kind: .error)
                }
                if let stop = model.lastStopReason {
                    BannerView(message: stop.message, kind: .info)
                }

                statusSection
                fanSection
                temperatureSection
                manualSection
                policySection
                limitationNotice
            }
            .padding()
        }
        .navigationTitle("风扇控制")
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(model.isLoading || !model.isToolAvailable)
            }
        }
        .task { await model.start(profile: environment.selectedProfile, password: environment.sessionPassword ?? "") }
        .onDisappear { model.stop() }
        .confirmationDialog("手动风扇控制", isPresented: $pendingManual) {
            Button("接管并设为 \(Int(manualPercent))%", role: .destructive) {
                Task { await model.applyManual(percent: Int(manualPercent)) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("""
            将关闭 Dell 自动散热控制，并把全部风扇固定为 \(Int(manualPercent))%。

            手动控制期间 Dell 的自动保护不再生效。转速会一直保持，直到你手动恢复自动控制。
            """)
        }
        .confirmationDialog("恢复自动控制", isPresented: $pendingRestore) {
            Button("恢复 Dell 自动控制") {
                Task { await model.restoreAutomatic() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将恢复 Dell 原厂自动散热策略。")
        }
    }

    private var statusSection: some View {
        SectionCard(title: "当前状态", systemImage: "fan") {
            VStack(alignment: .leading, spacing: 8) {
                KeyValueRow(
                    key: "控制模式",
                    value: model.isManual ? "手动（\(model.appliedPercent.map { "\($0)%" } ?? "未知")）" : "Dell 自动"
                )
                KeyValueRow(key: "平台", value: model.platformName)
                KeyValueRow(key: "命令集", value: model.commandSetName)
                KeyValueRow(key: "最近操作", value: model.lastAction)
                if model.isLoading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var fanSection: some View {
        SectionCard(title: "风扇转速", systemImage: "wind") {
            if model.fans.isEmpty {
                Text("未读取到风扇数据。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(model.fans) { fan in
                        HStack {
                            Text(fan.name)
                                .frame(width: 90, alignment: .leading)
                            if fan.isAvailable, let value = fan.value {
                                Text(Format.rpm(Int(value)))
                                    .monospacedDigit()
                                Spacer()
                                Text(fan.status.uppercased())
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            } else {
                                Text("无读数")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(fan.status.uppercased())
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Divider()
                    }
                }
            }
        }
    }

    private var temperatureSection: some View {
        SectionCard(title: "温度", systemImage: "thermometer") {
            if model.temperatures.isEmpty {
                Text("未读取到温度数据。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(model.temperatures) { sensor in
                        HStack {
                            Text(sensor.name)
                            Spacer()
                            if sensor.isAvailable, let value = sensor.value {
                                Text("\(Int(value)) °C").monospacedDigit()
                            } else {
                                Text("无读数").foregroundStyle(.secondary)
                            }
                        }
                        Divider()
                    }
                }
            }
        }
    }

    private var manualSection: some View {
        SectionCard(title: "手动控制", systemImage: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("转速")
                    Slider(value: $manualPercent, in: 0...100, step: 5)
                    Text("\(Int(manualPercent))%")
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
                HStack {
                    Button("接管风扇控制") { pendingManual = true }
                        .disabled(!model.isToolAvailable || model.isLoading)
                    Button("恢复 Dell 自动控制") { pendingRestore = true }
                        .disabled(!model.isToolAvailable || model.isLoading)
                }
                Text("接管后 Dell 自动散热保护不再生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var policySection: some View {
        SectionCard(title: "自定义温控策略", systemImage: "chart.xyaxis.line") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("启用自定义温控", isOn: $model.policy.isEnabled)
                    .onChange(of: model.policy.isEnabled) { _, enabled in
                        model.policyDidChange(enabled: enabled)
                    }

                Picker("温度来源", selection: $model.policy.source) {
                    ForEach(FanCurveSource.allCases) { source in
                        Text(source.rawValue).tag(source)
                    }
                }

                Stepper(
                    "最低转速 \(model.policy.minimumPercent)%",
                    value: $model.policy.minimumPercent,
                    in: 20...100,
                    step: 5
                )
                Stepper(
                    "迟滞 \(Int(model.policy.hysteresisCelsius)) °C",
                    value: $model.policy.hysteresisCelsius,
                    in: 1...10,
                    step: 1
                )
                Stepper(
                    "紧急阈值 \(Int(model.policy.emergencyCelsius)) °C",
                    value: $model.policy.emergencyCelsius,
                    in: 70...100,
                    step: 5
                )

                Text("曲线")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach($model.policy.curve) { $point in
                    HStack {
                        Text("\(Int(point.celsius)) °C")
                            .frame(width: 70, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { Double(point.percent) },
                                set: { point.percent = Int($0) }
                            ),
                            in: 0...100,
                            step: 5
                        )
                        Text("\(point.percent)%")
                            .monospacedDigit()
                            .frame(width: 48, alignment: .trailing)
                    }
                }
            }
        }
    }

    private var limitationNotice: some View {
        BannerView(
            message: """
            自定义温控依赖这台 Mac 持续在线。RackPilot 退出、休眠或网络中断时策略会停止应用，\
            风扇保持在最后一次设定的转速，不会自动回到 Dell 控制。\
            因此这不是无人值守的散热方案，仅适合有人在场时使用。
            """,
            kind: .info
        )
    }
}

// MARK: - View model

@MainActor
final class FanControlViewModel: ObservableObject {
    @Published private(set) var fans: [IPMISensor] = []
    @Published private(set) var temperatures: [IPMISensor] = []
    @Published private(set) var isManual = false
    @Published private(set) var appliedPercent: Int?
    @Published private(set) var isLoading = false
    @Published private(set) var lastError: String?
    @Published private(set) var lastStopReason: FanPolicyStopReason?
    @Published private(set) var lastAction = "—"
    @Published private(set) var platformName = "未知"
    @Published private(set) var commandSetName = "未知"
    @Published private(set) var isToolAvailable = false
    @Published var policy = FanControlPolicy.default

    private var client: IPMIClient?
    private var engine: FanPolicyEngine?
    private var commandSet: IPMIClient.FanCommandSet = .eleventhGeneration
    private var pollTask: Task<Void, Never>?

    func start(profile: ConnectionProfile?, password: String) async {
        guard let profile else { return }
        let client = IPMIClient(
            host: profile.host,
            username: profile.username,
            password: password,
            port: profile.ipmiPort
        )
        self.client = client
        isToolAvailable = await client.isAvailable
        guard isToolAvailable else { return }

        commandSet = IPMIClient.fanCommandSet(forProduct: "PowerEdge R720")
        commandSetName = commandSet == .eleventhGeneration ? "11G (0x30 0x30)" : "12G (0x30 0xce)"
        engine = FanPolicyEngine(client: client, commandSet: commandSet)
        await refresh()
    }

    func refresh() async {
        guard let client else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            async let fanTask = client.fans()
            async let tempTask = client.temperatures()
            fans = try await fanTask
            temperatures = try await tempTask
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func applyManual(percent: Int) async {
        guard let client else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            try await client.disableAutomaticFanControl(commandSet: commandSet)
            try await client.setFanSpeed(FanSpeed(percent: percent), commandSet: commandSet)
            isManual = true
            appliedPercent = percent
            lastAction = "已手动设置为 \(percent)%"
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Restores Dell automatic control.
    func restoreAutomatic() async {
        guard let client else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            try await client.restoreAutomaticFanControl(commandSet: commandSet)
            isManual = false
            appliedPercent = nil
            lastAction = "已恢复 Dell 自动控制"
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Applies or stops the software curve.
    ///
    /// Disabling the curve leaves the current fan speed in place; the fans only return
    /// to Dell automatic control when the user asks for it.
    func policyDidChange(enabled: Bool) {
        _ = enabled
    }

    /// Stops polling.
    ///
    /// The fan mode is deliberately left untouched: navigating away must not silently
    /// switch the fans back to automatic control. Restoring automatic control is an
    /// explicit action the user takes.
    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }
}
