import AppKit
import SwiftUI
import TidyCore

enum MenuBarFigure: String, CaseIterable, Identifiable {
    case cpu, memory, temperature, network

    var id: Self { self }

    var title: String {
        switch self {
        case .cpu: "Processor"
        case .memory: "Memory"
        case .temperature: "Temperature"
        case .network: "Network"
        }
    }

    func text(_ reading: HealthReading) -> String {
        switch self {
        case .cpu: "CPU \(Int((reading.cpuUsage * 100).rounded()))%"
        case .memory: "RAM \(Int((Double(reading.memoryUsed) / Double(max(1, reading.memoryTotal)) * 100).rounded()))%"
        case .temperature: degrees(reading.thermals?.cpu)
        case .network: "↓\(rate(reading.networkInRate))"
        }
    }

    static let limit = 3

    static func chosen(_ stored: String) -> [MenuBarFigure] {
        stored.split(separator: ",").compactMap { MenuBarFigure(rawValue: String($0)) }
    }
}

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @AppStorage("menuBarExtras") private var extras = ""
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let reading = model.health.reading
        HStack(spacing: 4) {
            Image(systemName: reading.diskFree < Housekeeping.lowSpace ? "exclamationmark.circle" : "sparkles")
            Text(([Bytes.string(reading.diskFree)] + MenuBarFigure.chosen(extras).map { $0.text(reading) }).joined(separator: "  "))
                .monospacedDigit()
        }
        .onAppear {
            model.openMainWindow = {
                openWindow(id: "main")
                NSApp.activate()
            }
        }
    }
}

struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let reading = model.health.reading
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Tidy").font(.system(.title3, design: .rounded, weight: .bold))
                Spacer()
                Text("On for \(uptimeText(reading.uptime))").font(.caption).foregroundStyle(.secondary)
            }
            meter("Processor", symbol: "cpu", value: reading.cpuUsage, text: "\(Int((reading.cpuUsage * 100).rounded()))%", palette: Palette(start: Color(hex: 0x5EEAD4), end: Color(hex: 0x22C55E)))
            meter("Memory", symbol: "memorychip", value: fraction(reading.memoryUsed, reading.memoryTotal), text: "\(Bytes.string(reading.memoryUsed)) of \(Bytes.string(reading.memoryTotal))", palette: Palette(start: Color(hex: 0xA78BFA), end: Color(hex: 0xEC4899)))
            meter("Storage", symbol: "internaldrive", value: fraction(reading.diskUsed, reading.diskTotal), text: "\(Bytes.string(reading.diskFree)) free", palette: Module.spaceLens.palette)
            HStack {
                figure("thermometer.medium", degrees(reading.thermals?.cpu), "CPU")
                figure("fan", fanText(reading.thermals?.fans.first).replacingOccurrences(of: "Fan ", with: ""), "fan")
                figure("arrow.down", rate(reading.networkInRate), "down")
                figure("arrow.up", rate(reading.networkOutRate), "up")
            }
            if let battery = reading.battery {
                meter("Battery", symbol: "battery.75percent", value: Double(battery.percent) / 100, text: "\(battery.percent)%, health \(Int((battery.health * 100).rounded()))%", palette: Module.startup.palette)
            }
            Divider()
            PanelTidyUp(session: model.home)
            Text(model.housekeeper.statusLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Button("Open Tidy") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                .buttonStyle(.glass)
                Spacer()
                SettingsLink { Text("Settings") }
                    .buttonStyle(.borderless)
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private func figure(_ symbol: String, _ value: String, _ caption: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: symbol).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(caption).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func fraction(_ part: Int64, _ whole: Int64) -> Double {
        whole > 0 ? Double(part) / Double(whole) : 0
    }

    private func meter(_ title: String, symbol: String, value: Double, text: String, palette: Palette) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(title, systemImage: symbol).font(.callout.weight(.medium))
                Spacer()
                Text(text).font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.1))
                    Capsule().fill(palette.gradient).frame(width: max(6, proxy.size.width * min(1, value)))
                }
            }
            .frame(height: 6)
            .animation(.smooth, value: value)
        }
    }
}

private struct PanelTidyUp: View {
    let session: CleanupSession
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            switch session.phase {
            case .review(let groups) where !groups.isEmpty:
                Button("Tidy up") { session.clean(model.locations) }
                    .buttonStyle(.glassProminent)
                    .tint(Module.dashboard.palette.end)
                    .disabled(session.selection.isEmpty)
            case .scanning, .cleaning:
                ProgressView().controlSize(.small)
            default:
                Button("Check") { session.scan(model.locations) }
                    .buttonStyle(.glass)
            }
        }
    }

    private var headline: String {
        switch session.phase {
        case .idle: "Not checked yet"
        case .scanning: "Checking…"
        case .review(let groups): groups.isEmpty ? "All tidy" : "\(Bytes.string(session.selectedBytes)) ready to clean"
        case .cleaning: "Cleaning…"
        case .done(let report): "Freed \(Bytes.string(report.freedBytes))"
        }
    }

    private var detail: String {
        switch session.phase {
        case .review(let groups) where !groups.isEmpty: "Caches, logs, old build folders and the Trash"
        case .done(let report) where report.trashedBytes > 0: "Empty the Trash to free the rest."
        default: ""
        }
    }
}

struct SettingsView: View {
    @AppStorage("look") private var look: Look = .system
    @AppStorage("largeFileMinimumMB") private var largeFileMinimumMB = 100
    @AppStorage("showMenuBarMonitor") private var showMenuBarMonitor = true
    @AppStorage("menuBarExtras") private var extras = ""
    @State private var startAtLogin = LoginItem.isEnabled

    private var chosen: [MenuBarFigure] { MenuBarFigure.chosen(extras) }

    private func extraBinding(_ figure: MenuBarFigure) -> Binding<Bool> {
        Binding {
            chosen.contains(figure)
        } set: { on in
            let next = on ? chosen + [figure] : chosen.filter { $0 != figure }
            extras = next.map(\.rawValue).joined(separator: ",")
        }
    }

    var body: some View {
        Form {
            Picker("Look", selection: $look) {
                ForEach(Look.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(look == .midnight ? "Always dark, with each section's colour glowing behind it." : "Follows your Mac's light or dark appearance.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Picker("Large files start at", selection: $largeFileMinimumMB) {
                ForEach([50, 100, 250, 500, 1000], id: \.self) { Text(Bytes.string(Int64($0) * 1_000_000)).tag($0) }
            }
            Toggle("Show Tidy in the menu bar", isOn: $showMenuBarMonitor)
            LabeledContent("Also show in the menu bar") {
                VStack(alignment: .leading) {
                    ForEach(MenuBarFigure.allCases) { figure in
                        Toggle(figure.title, isOn: extraBinding(figure))
                            .disabled(!chosen.contains(figure) && chosen.count >= MenuBarFigure.limit)
                    }
                }
            }
            Toggle("Start Tidy when you log in", isOn: $startAtLogin)
                .onChange(of: startAtLogin) { LoginItem.set(startAtLogin) }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize()
    }
}
