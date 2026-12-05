// SPDX-License-Identifier: Apache-2.0
//
//  ThermalView.swift
//  RackPilot
//
//  Temperature sensors (with thresholds), fan inventory and live temperature
//  history. Manual fan control is intentionally not offered: iDRAC7 automatic
//  thermal protection must stay in charge.
//

import SwiftUI
import Charts

struct ThermalSample: Identifiable {
    let id = UUID()
    let date: Date
    let name: String
    let celsius: Double
}

@MainActor
final class ThermalViewModel: FeatureViewModel {
    @Published var thermal: RedfishResource?
    @Published var temperatures: [RedfishResource] = []
    @Published var fans: [RedfishResource] = []
    @Published var samples: [ThermalSample] = []
    @Published var isPolling = false

    func exportCSV() -> String {
        var lines = ["name,reading_celsius,warning_threshold,critical_threshold,state"]
        for sensor in temperatures {
            let fields = [
                sensor.json.string(at: "Name") ?? "",
                sensor.json.string(at: "ReadingCelsius") ?? "",
                sensor.json.string(at: "UpperThresholdNonCritical") ?? "",
                sensor.json.string(at: "UpperThresholdCritical") ?? "",
                sensor.json.string(at: "Status.State") ?? "",
            ].map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    func load(service: iDRACService) async {
        await perform {
            self.thermal = try await service.thermal()
            self.temperatures = (try? await service.temperatures()) ?? []
            self.fans = (try? await service.fans()) ?? []
            self.appendSample()
        }
    }

    private func appendSample() {
        let now = Date()
        for sensor in temperatures {
            guard let name = sensor.json.string(at: "Name"),
                  let value = sensor.json.double(at: "ReadingCelsius") else { continue }
            samples.append(ThermalSample(date: now, name: name, celsius: value))
        }
        samples = Array(samples.suffix(600))
    }

    func startPolling(service: iDRACService) async {
        guard !isPolling else { return }
        isPolling = true
        while isPolling {
            if let sensors = try? await service.temperatures() {
                self.temperatures = sensors
                self.appendSample()
            }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
    }

    func stopPolling() { isPolling = false }

    var sensorNames: [String] {
        Array(Set(samples.map(\.name))).sorted()
    }
}

struct ThermalView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = ThermalViewModel()
    @State private var selectedSensor: String?
    @State private var exportDocument: ExportDocument?

    var body: some View {
        FeatureScaffold(
            title: "温度与风扇",
            subtitle: "阈值与健康状态来自设备",
            updated: model.lastUpdated,
            isLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasContent: model.thermal != nil,
            refresh: { await reload() },
            toolbar: AnyView(
                HStack(spacing: 8) {
                Button("导出 CSV") { exportDocument = ExportDocument(text: model.exportCSV()) }
                Toggle(model.isPolling ? "停止实时采样" : "实时采样（5 秒）", isOn: Binding(
                    get: { model.isPolling },
                    set: { enabled in
                        if enabled {
                            Task { await model.startPolling(service: environment.service!) }
                        } else {
                            model.stopPolling()
                        }
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                }
            )
        ) {
            VStack(alignment: .leading, spacing: 16) {
                chartSection
                temperatureSection
                fanSection
                rawSection
            }
        }
        .task {
            model.reloadHandler = { [weak model] in await model?.load(service: environment.service!) }
            await reload()
        }
        .onDisappear { model.stopPolling() }
        .sheet(item: $exportDocument) { document in
            ExportSheet(document: document, suggestedName: "rackpilot-thermal.csv")
        }
    }

    private func reload() async {
        guard let service = environment.service else { return }
        await model.load(service: service)
    }

    private var chartSection: some View {
        SectionCard(title: "温度曲线", systemImage: "chart.xyaxis.line") {
            if model.samples.count < 2 {
                Text("开启“实时采样”后在此显示温度曲线。")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("传感器", selection: $selectedSensor) {
                        Text("全部").tag(String?.none)
                        ForEach(model.sensorNames, id: \.self) { name in
                            Text(name).tag(String?.some(name))
                        }
                    }
                    .frame(width: 320)
                    Chart(model.samples.filter { selectedSensor == nil || $0.name == selectedSensor }) { sample in
                        LineMark(
                            x: .value("时间", sample.date),
                            y: .value("温度 (°C)", sample.celsius),
                            series: .value("传感器", sample.name)
                        )
                        .interpolationMethod(.monotone)
                    }
                    .frame(height: 220)
                }
            }
        }
    }

    private var temperatureSection: some View {
        SectionCard(title: "温度传感器（\(model.temperatures.count)）", systemImage: "thermometer.medium") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.temperatures) { sensor in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(sensor.json.string(at: "Name") ?? sensor.id)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            HealthBadge(state: sensor.health)
                        }
                        KeyValueRow(key: "当前读数", value: Format.temperature(sensor.json.double(at: "ReadingCelsius")))
                        KeyValueRow(key: "警告阈值", value: Format.temperature(sensor.json.double(at: "UpperThresholdNonCritical")))
                        KeyValueRow(key: "严重阈值", value: Format.temperature(sensor.json.double(at: "UpperThresholdCritical")))
                        KeyValueRow(key: "状态", value: sensor.json.string(at: "Status.State"))
                        KeyValueRow(key: "物理上下文", value: sensor.json.string(at: "PhysicalContext"))
                    }
                    .padding(.vertical, 6)
                    Divider()
                }
            }
        }
    }

    private var fanSection: some View {
        SectionCard(title: "风扇（\(model.fans.count)）", systemImage: "fan") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.fans) { fan in
                    HStack {
                        Text(fan.json.string(at: "Name") ?? fan.id)
                        Spacer()
                        Text(fan.json.string(at: "Reading") ?? "—")
                            .monospacedDigit()
                        HealthBadge(state: fan.health)
                    }
                    .padding(.vertical, 4)
                    Divider()
                }
            }
        }
    }

    private var rawSection: some View {
        SectionCard(title: "原始属性（Thermal）", systemImage: "curlybraces") {
            JSONDetailList(json: model.thermal?.json ?? .object([:]))
        }
    }
}
