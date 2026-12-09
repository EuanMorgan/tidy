import Charts
import SwiftUI
import TidyCore

struct DashboardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                FullDiskAccessBanner()
                HStack(alignment: .top, spacing: 20) {
                    TidyUpCard(session: model.home)
                        .frame(maxWidth: .infinity)
                    StorageCard(reading: model.health.reading)
                        .frame(width: 300)
                }
                HStack(alignment: .top, spacing: 20) {
                    CPUCard(history: model.health.cpuHistory, current: model.health.reading.cpuUsage)
                    MemoryCard(reading: model.health.reading)
                    if let battery = model.health.reading.battery {
                        BatteryCard(battery: battery)
                    } else {
                        UptimeCard(uptime: model.health.reading.uptime)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                ToolsRow()
            }
            .padding(32)
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Host.current().localizedName ?? "My Mac")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text(model.housekeeper.statusLine)
                .font(.title3)
                .foregroundStyle(.secondary)
        }
    }
}

func uptimeText(_ uptime: TimeInterval) -> String {
    let formatter = DateComponentsFormatter()
    formatter.allowedUnits = uptime > 86_400 ? [.day, .hour] : [.hour, .minute]
    formatter.unitsStyle = .full
    formatter.maximumUnitCount = 2
    return formatter.string(from: uptime) ?? ""
}

private struct CardTitle: View {
    let title: String
    let symbol: String
    let palette: Palette

    var body: some View {
        Label {
            Text(title).font(.headline)
        } icon: {
            Image(systemName: symbol).foregroundStyle(palette.gradient)
        }
    }
}

private struct TidyUpCard: View {
    let session: CleanupSession
    @Environment(AppModel.self) private var model
    @State private var isReviewing = false
    private let palette = Module.dashboard.palette

    var body: some View {
        GlassCard(padding: 24, cornerRadius: 28) {
            HStack(spacing: 28) {
                ScanRing(palette: palette, mode: ringMode, diameter: 170) { ringCenter }
                VStack(alignment: .leading, spacing: 12) {
                    Text(title)
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                    Text(detail)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if case .review(let groups) = session.phase, !groups.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(groups.prefix(4)) { group in
                                HStack {
                                    Image(systemName: group.symbol).frame(width: 18).foregroundStyle(palette.gradient)
                                    Text(group.title)
                                    Spacer()
                                    Text(Bytes.string(group.size)).monospacedDigit().foregroundStyle(.secondary)
                                }
                                .font(.callout)
                            }
                        }
                        .frame(maxWidth: 300)
                    }
                    actions
                }
                Spacer(minLength: 0)
            }
        }
        .sheet(isPresented: $isReviewing) {
            if case .review(let groups) = session.phase {
                ZStack {
                    ModuleBackground(palette: palette)
                    ReviewList(module: .dashboard, session: session, groups: groups)
                }
                .frame(width: 760, height: 620)
                .overlay(alignment: .topTrailing) {
                    Button("Done") { isReviewing = false }
                        .buttonStyle(.glass)
                        .padding(16)
                }
            }
        }
        .onChange(of: isReviewPhase) { if !isReviewPhase { isReviewing = false } }
    }

    private var isReviewPhase: Bool {
        if case .review = session.phase { true } else { false }
    }

    private var ringMode: RingMode {
        switch session.phase {
        case .idle: .resting
        case .scanning, .cleaning: .working
        case .review, .done: .filled(1)
        }
    }

    @ViewBuilder private var ringCenter: some View {
        switch session.phase {
        case .idle:
            Image(systemName: "sparkles").font(.system(size: 50, weight: .medium)).foregroundStyle(palette.gradient)
        case .scanning:
            BigBytes(bytes: session.progress.bytesFound, size: 30)
        case .review:
            BigBytes(bytes: session.foundBytes, size: 30)
        case .cleaning:
            Image(systemName: "sparkles").font(.system(size: 44)).foregroundStyle(palette.gradient).symbolEffect(.pulse)
        case .done(let report):
            BigBytes(bytes: report.freedBytes, size: 30)
        }
    }

    private var title: String {
        switch session.phase {
        case .idle: "Tidy up"
        case .scanning: "Checking your Mac…"
        case .review(let groups): groups.isEmpty ? "All tidy" : "Ready to clean"
        case .cleaning: "Cleaning…"
        case .done: "All tidy"
        }
    }

    private var detail: String {
        switch session.phase {
        case .idle: "Checks caches, logs, old build folders and the Trash in one go."
        case .scanning: session.progress.currentPath
        case .review(let groups): groups.isEmpty ? "Nothing to clean right now." : "Caches, logs, old build folders and the Trash. All of it is safe to remove."
        case .cleaning: "Removing the items you ticked."
        case .done(let report): "Freed \(Bytes.string(report.freedBytes)).\(report.failures.isEmpty ? "" : " \(report.failures.count) items couldn't be removed.")"
        }
    }

    @ViewBuilder private var actions: some View {
        HStack {
            switch session.phase {
            case .idle, .done:
                Button("Check again") { session.scan(model.locations) }
                    .buttonStyle(.glassProminent)
                    .tint(palette.end)
                    .controlSize(.large)
            case .scanning:
                Button("Stop") { session.cancel() }
                    .buttonStyle(.glass)
                    .controlSize(.large)
            case .review(let groups):
                if !groups.isEmpty {
                    Button("Tidy up \(Bytes.string(session.selectedBytes))") { session.clean(model.locations) }
                        .buttonStyle(.glassProminent)
                        .tint(palette.end)
                        .controlSize(.large)
                        .disabled(session.selection.isEmpty)
                    Button("Review") { isReviewing = true }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                } else {
                    Button("Check again") { session.scan(model.locations) }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                }
            case .cleaning:
                EmptyView()
            }
        }
        .padding(.top, 4)
    }
}

private struct ToolsRow: View {
    @Environment(AppModel.self) private var model
    private let tools: [Module] = [.developer, .largeFiles, .duplicates, .spaceLens, .uninstaller, .startup]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("More tools")
                .font(.headline)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                ForEach(tools) { module in
                    Button { model.selection = module } label: {
                        Label { Text(module.title) } icon: { Image(systemName: module.symbol).foregroundStyle(module.palette.gradient) }
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .help(module.blurb)
                }
            }
        }
    }
}

private struct StorageCard: View {
    let reading: HealthReading
    @Environment(AppModel.self) private var model
    private let palette = Module.spaceLens.palette

    var body: some View {
        let fraction = reading.diskTotal > 0 ? Double(reading.diskUsed) / Double(reading.diskTotal) : 0
        GlassCard(padding: 22, cornerRadius: 28) {
            VStack(alignment: .leading, spacing: 14) {
                CardTitle(title: "Storage", symbol: "internaldrive", palette: palette)
                BigBytes(bytes: reading.diskFree, size: 40)
                Text("free of \(Bytes.string(reading.diskTotal))")
                    .foregroundStyle(.secondary)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.primary.opacity(0.08))
                        Capsule().fill(fraction > 0.9 ? AnyShapeStyle(Color.red.gradient) : AnyShapeStyle(palette.gradient))
                            .frame(width: proxy.size.width * fraction)
                    }
                }
                .frame(height: 12)
                Text(fraction > 0.9 ? "Your disk is nearly full. macOS slows down when free space runs low." : "\(Int((fraction * 100).rounded()))% used")
                    .font(.callout)
                    .foregroundStyle(fraction > 0.9 ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                Button("Open Space Lens") { model.selection = .spaceLens }
                    .buttonStyle(.glass)
            }
        }
    }
}

private struct CPUCard: View {
    let history: [Double]
    let current: Double
    private let palette = Palette(start: Color(hex: 0x5EEAD4), end: Color(hex: 0x22C55E))

    var body: some View {
        GlassCard(padding: 20, cornerRadius: 24) {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(title: "Processor", symbol: "cpu", palette: palette)
                Text("\(Int((current * 100).rounded()))%")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Chart(Array(history.enumerated()), id: \.offset) { point in
                    AreaMark(x: .value("Time", point.offset), y: .value("Load", point.element))
                        .foregroundStyle(LinearGradient(colors: [palette.start.opacity(0.5), palette.start.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Time", point.offset), y: .value("Load", point.element))
                        .foregroundStyle(palette.gradient)
                        .interpolationMethod(.monotone)
                }
                .chartYScale(domain: 0...1)
                .chartXScale(domain: 0...59)
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(height: 54)
            }
        }
    }
}

private struct MemoryCard: View {
    let reading: HealthReading
    private let palette = Palette(start: Color(hex: 0xA78BFA), end: Color(hex: 0xEC4899))

    var body: some View {
        let fraction = reading.memoryTotal > 0 ? Double(reading.memoryUsed) / Double(reading.memoryTotal) : 0
        GlassCard(padding: 20, cornerRadius: 24) {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(title: "Memory", symbol: "memorychip", palette: palette)
                HStack(spacing: 16) {
                    ScanRing(palette: palette, mode: .filled(fraction), diameter: 64) {
                        Text("\(Int((fraction * 100).rounded()))%")
                            .font(.system(.callout, design: .rounded, weight: .semibold))
                            .monospacedDigit()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Bytes.string(reading.memoryUsed))
                            .font(.system(.title3, design: .rounded, weight: .semibold))
                        Text("of \(Bytes.string(reading.memoryTotal)) in use")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text(pressureText)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(pressureColor)
                    }
                }
            }
        }
    }

    private var pressureText: String {
        switch reading.memoryPressure {
        case .normal: "Pressure is normal"
        case .warning: "Memory is getting tight"
        case .critical: "Memory is very tight"
        }
    }

    private var pressureColor: Color {
        switch reading.memoryPressure {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        }
    }
}

private struct BatteryCard: View {
    let battery: HealthReading.Battery
    private let palette = Palette(start: Color(hex: 0xA3E635), end: Color(hex: 0x16A34A))

    var body: some View {
        GlassCard(padding: 20, cornerRadius: 24) {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(title: "Battery", symbol: battery.isCharging ? "battery.100percent.bolt" : "battery.75percent", palette: palette)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(battery.percent)%")
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text(battery.isCharging ? "charging" : battery.isPluggedIn ? "plugged in" : "on battery")
                        .foregroundStyle(.secondary)
                }
                Text("Health \(Int((battery.health * 100).rounded()))%, \(battery.cycleCount) cycles")
                    .font(.callout)
                    .foregroundStyle(battery.health < 0.8 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
        }
    }
}

private struct UptimeCard: View {
    let uptime: TimeInterval
    private let palette = Palette(start: Color(hex: 0xFDE047), end: Color(hex: 0xF59E0B))

    var body: some View {
        GlassCard(padding: 20, cornerRadius: 24) {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(title: "Uptime", symbol: "clock", palette: palette)
                Text(uptimeText(uptime))
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                Text(uptime > 7 * 86_400 ? "A restart clears memory and applies updates." : "Restarted recently.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
