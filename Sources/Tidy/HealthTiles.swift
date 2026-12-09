import Charts
import SwiftUI
import TidyCore

struct HealthGrid: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let reading = model.health.reading
        let history = model.health.history
        Grid(horizontalSpacing: 16, verticalSpacing: 16) {
            GridRow {
                HealthTile(metric: .processor, value: percent(reading.cpuUsage), caption: reading.topProcesses.first.map { "Busiest: \($0.name)" } ?? "Idle",
                           series: [history.map(\.cpuUsage)]) { ProcessorDetail(reading: reading, history: history) }
                HealthTile(metric: .memory, value: Bytes.string(reading.memoryUsed), caption: pressureText(reading.memoryPressure),
                           captionColor: pressureColor(reading.memoryPressure),
                           series: [history.map { Double($0.memoryUsed) / Double(max(1, $0.memoryTotal)) }]) { MemoryDetail(reading: reading) }
                HealthTile(metric: .temperature, value: degrees(reading.thermals?.cpu), caption: fanText(reading.thermals?.fans.first),
                           series: [history.map { ($0.thermals?.cpu ?? 0) / 110 }]) { TemperatureDetail(reading: reading) }
                if let battery = reading.battery {
                    HealthTile(metric: .battery, value: "\(battery.percent)%", caption: batteryCaption(battery), captionColor: battery.health < 0.8 ? .orange : .secondary,
                               series: nil) { BatteryDetail(battery: battery) }
                } else {
                    HealthTile(metric: .uptime, value: uptimeText(reading.uptime), caption: "Since the last restart", series: nil) { EmptyView() }
                }
            }
            GridRow {
                HealthTile(metric: .graphics, value: reading.gpuUsage.map(percent) ?? "–", caption: "Graphics load",
                           series: [history.map { $0.gpuUsage ?? 0 }]) { SeriesDetail(metric: .graphics, history: history, lines: [("Load", { $0.gpuUsage ?? 0 })], format: percent) }
                HealthTile(metric: .disk, value: rate(reading.diskReadRate + reading.diskWriteRate), caption: "Read \(rate(reading.diskReadRate)), write \(rate(reading.diskWriteRate))",
                           series: normalised([history.map(\.diskReadRate), history.map(\.diskWriteRate)])) {
                    SeriesDetail(metric: .disk, history: history, lines: [("Read", \.diskReadRate), ("Write", \.diskWriteRate)], format: rate)
                }
                HealthTile(metric: .network, value: rate(reading.networkInRate), caption: "Down. Up \(rate(reading.networkOutRate))",
                           series: normalised([history.map(\.networkInRate), history.map(\.networkOutRate)])) {
                    SeriesDetail(metric: .network, history: history, lines: [("Down", \.networkInRate), ("Up", \.networkOutRate)], format: rate)
                }
                if reading.battery != nil {
                    HealthTile(metric: .uptime, value: uptimeText(reading.uptime), caption: reading.uptime > 7 * 86_400 ? "A restart clears memory and applies updates." : "Restarted recently",
                               series: nil) { EmptyView() }
                } else {
                    Color.clear
                }
            }
        }
    }

    private func normalised(_ series: [[Double]]) -> [[Double]] {
        let peak = max(1, series.flatMap { $0 }.max() ?? 1)
        return series.map { $0.map { $0 / peak } }
    }
}

enum HealthMetric {
    case processor, memory, temperature, battery, graphics, disk, network, uptime

    var title: String {
        switch self {
        case .processor: "Processor"
        case .memory: "Memory"
        case .temperature: "Temperature"
        case .battery: "Battery"
        case .graphics: "Graphics"
        case .disk: "Disk activity"
        case .network: "Network"
        case .uptime: "Uptime"
        }
    }

    var symbol: String {
        switch self {
        case .processor: "cpu"
        case .memory: "memorychip"
        case .temperature: "thermometer.medium"
        case .battery: "battery.75percent"
        case .graphics: "square.stack.3d.up"
        case .disk: "internaldrive"
        case .network: "network"
        case .uptime: "clock"
        }
    }

    var palette: Palette {
        switch self {
        case .processor: Palette(start: Color(hex: 0x5EEAD4), end: Color(hex: 0x22C55E))
        case .memory: Palette(start: Color(hex: 0xA78BFA), end: Color(hex: 0xEC4899))
        case .temperature: Palette(start: Color(hex: 0xFDBA74), end: Color(hex: 0xEF4444))
        case .battery: Palette(start: Color(hex: 0xA3E635), end: Color(hex: 0x16A34A))
        case .graphics: Palette(start: Color(hex: 0x67E8F9), end: Color(hex: 0x6366F1))
        case .disk: Palette(start: Color(hex: 0x93C5FD), end: Color(hex: 0x2563EB))
        case .network: Palette(start: Color(hex: 0xF0ABFC), end: Color(hex: 0x8B5CF6))
        case .uptime: Palette(start: Color(hex: 0xFDE047), end: Color(hex: 0xF59E0B))
        }
    }
}

struct HealthTile<Detail: View>: View {
    let metric: HealthMetric
    let value: String
    let caption: String
    var captionColor: Color = .secondary
    let series: [[Double]]?
    @ViewBuilder let detail: () -> Detail
    @State private var showsDetail = false

    var body: some View {
        Button { showsDetail = Detail.self != EmptyView.self } label: {
            VStack(alignment: .leading, spacing: 8) {
                Label { Text(metric.title).font(.subheadline.weight(.semibold)) } icon: {
                    Image(systemName: metric.symbol).foregroundStyle(metric.palette.gradient)
                }
                Text(value)
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(captionColor)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let series {
                    Sparkline(series: series, palette: metric.palette).frame(height: 26)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
            .padding(16)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
        .popover(isPresented: $showsDetail, arrowEdge: .bottom) {
            detail()
                .padding(20)
                .frame(width: 340)
        }
    }
}

struct Sparkline: View {
    let series: [[Double]]
    let palette: Palette

    var body: some View {
        Chart {
            ForEach(Array(series.enumerated()), id: \.offset) { line, values in
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    LineMark(x: .value("Time", index), y: .value("Value", min(1, value)), series: .value("Line", line))
                        .foregroundStyle(line == 0 ? palette.start : palette.end)
                        .interpolationMethod(.monotone)
                }
            }
        }
        .chartYScale(domain: 0...1)
        .chartXScale(domain: 0...59)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
    }
}

private struct DetailHeader: View {
    let metric: HealthMetric

    var body: some View {
        Label { Text(metric.title).font(.headline) } icon: { Image(systemName: metric.symbol).foregroundStyle(metric.palette.gradient) }
    }
}

private struct DetailRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.callout)
    }
}

private struct ProcessorDetail: View {
    let reading: HealthReading
    let history: [HealthReading]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DetailHeader(metric: .processor)
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(Array(reading.cpuPerCore.enumerated()), id: \.offset) { _, load in
                    VStack {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 3).fill(HealthMetric.processor.palette.gradient).frame(height: max(3, 60 * load))
                    }
                }
            }
            .frame(height: 60)
            Text("\(reading.cpuPerCore.count) cores").font(.caption).foregroundStyle(.secondary)
            ProcessList(processes: reading.topProcesses)
        }
    }
}

private struct ProcessList: View {
    let processes: [HealthReading.ProcessUsage]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Busiest apps").font(.subheadline.weight(.semibold))
            if processes.isEmpty {
                Text("Measuring…").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(processes) { process in
                HStack {
                    Text(process.name).lineLimit(1)
                    Spacer()
                    Text(percent(process.cpu)).monospacedDigit().foregroundStyle(.secondary)
                    Text(Bytes.string(process.memory)).monospacedDigit().foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
                }
                .font(.callout)
            }
        }
    }
}

private struct MemoryDetail: View {
    let reading: HealthReading

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeader(metric: .memory)
            DetailRow(label: "In use", value: "\(Bytes.string(reading.memoryUsed)) of \(Bytes.string(reading.memoryTotal))")
            DetailRow(label: "Swap", value: Bytes.string(reading.swapUsed))
            DetailRow(label: "Pressure", value: pressureText(reading.memoryPressure))
            Text("Swap is memory macOS moved to disk. A lot of it with high pressure means your Mac needs more memory for what you run.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct TemperatureDetail: View {
    let reading: HealthReading

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeader(metric: .temperature)
            DetailRow(label: "Processor", value: degrees(reading.thermals?.cpu))
            DetailRow(label: "Graphics", value: degrees(reading.thermals?.gpu))
            DetailRow(label: "Battery", value: degrees(reading.thermals?.battery))
            DetailRow(label: "SSD", value: degrees(reading.thermals?.ssd))
            ForEach(Array((reading.thermals?.fans ?? []).enumerated()), id: \.offset) { index, fan in
                DetailRow(label: reading.thermals?.fans.count == 1 ? "Fan" : "Fan \(index + 1)", value: fanText(fan))
                ProgressView(value: max(0, fan.rpm - fan.minimum), total: max(1, fan.maximum - fan.minimum)).tint(.orange)
            }
            DetailRow(label: "macOS says", value: thermalText(reading.thermalState))
            Text("Apple chips run hot under load by design. macOS speeds the fan up, then slows the chip down if it has to.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct BatteryDetail: View {
    let battery: HealthReading.Battery

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeader(metric: .battery)
            DetailRow(label: "Charge", value: "\(battery.percent)%, \(battery.isCharging ? "charging" : battery.isPluggedIn ? "plugged in" : "on battery")")
            if let minutes = battery.minutesLeft {
                DetailRow(label: battery.isCharging ? "Until full" : "Time left", value: Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
            }
            if let watts = battery.powerDraw, abs(watts) >= 0.1 {
                DetailRow(label: watts > 0 ? "Using" : "Charging at", value: String(format: "%.1f W", abs(watts)))
            }
            DetailRow(label: "Health", value: "\(Int((battery.health * 100).rounded()))%")
            DetailRow(label: "Charge cycles", value: "\(battery.cycleCount)")
            Text("Health is how much charge the battery holds compared with when it was new. Apple suggests a service below 80%.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SeriesDetail: View {
    let metric: HealthMetric
    let history: [HealthReading]
    let lines: [(String, (HealthReading) -> Double)]
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DetailHeader(metric: metric)
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                DetailRow(label: line.0, value: format(history.last.map(line.1) ?? 0))
            }
            Chart {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    ForEach(Array(history.enumerated()), id: \.offset) { offset, reading in
                        LineMark(x: .value("Time", offset), y: .value(line.0, line.1(reading)), series: .value("Line", line.0))
                            .foregroundStyle(index == 0 ? metric.palette.start : metric.palette.end)
                            .interpolationMethod(.monotone)
                    }
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(position: .trailing) { value in
                AxisGridLine()
                AxisValueLabel { Text(value.as(Double.self).map(format) ?? "") }
            } }
            .chartLegend(.hidden)
            .frame(height: 120)
            Text("The last two minutes.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }

func degrees(_ celsius: Double?) -> String { celsius.map { "\(Int($0.rounded()))°C" } ?? "–" }

func rate(_ bytesPerSecond: Double) -> String { "\(Bytes.string(Int64(bytesPerSecond)))/s" }

func fanText(_ fan: HealthReading.Thermals.Fan?) -> String {
    guard let fan else { return "No fan" }
    return fan.rpm < 100 ? "Fan off" : "Fan \(Int(fan.rpm.rounded())) rpm"
}

func batteryCaption(_ battery: HealthReading.Battery) -> String {
    let state = battery.isCharging ? "Charging" : battery.isPluggedIn ? "Plugged in" : "On battery"
    return "\(state), health \(Int((battery.health * 100).rounded()))%"
}

func pressureText(_ pressure: HealthReading.MemoryPressure) -> String {
    switch pressure {
    case .normal: "Pressure is normal"
    case .warning: "Memory is getting tight"
    case .critical: "Memory is very tight"
    }
}

func pressureColor(_ pressure: HealthReading.MemoryPressure) -> Color {
    switch pressure {
    case .normal: .green
    case .warning: .orange
    case .critical: .red
    }
}

func thermalText(_ state: ProcessInfo.ThermalState) -> String {
    switch state {
    case .nominal: "Normal"
    case .fair: "Warm"
    case .serious: "Hot, slowing down"
    case .critical: "Very hot"
    @unknown default: "Unknown"
    }
}
