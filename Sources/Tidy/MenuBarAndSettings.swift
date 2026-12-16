import AppKit
import SwiftUI
import TidyCore

extension MenuBarFigure {
    var title: String {
        switch self {
        case .freeSpace: "Free space"
        case .cpu: "Processor"
        case .memory: "Memory"
        case .temperature: "Temperature"
        case .network: "Network"
        }
    }

    var caption: String {
        switch self {
        case .freeSpace: "FREE"
        case .cpu: "CPU"
        case .memory: "RAM"
        case .temperature: "TEMP"
        case .network: "DOWN"
        }
    }

    func value(_ reading: HealthReading) -> String {
        switch self {
        case .freeSpace: Bytes.string(reading.diskFree)
        case .cpu: "\(Int((reading.cpuUsage * 100).rounded()))%"
        case .memory: "\(Int((Double(reading.memoryUsed) / Double(max(1, reading.memoryTotal)) * 100).rounded()))%"
        case .temperature: reading.thermals?.cpu.map { "\(Int($0.rounded()))°" } ?? "–"
        case .network: rate(reading.networkInRate)
        }
    }

    /// The longest value the figure can show. Its column is this wide, so the menu bar item keeps one width as the
    /// numbers change.
    var widest: String {
        switch self {
        case .freeSpace: "888.88 MB"
        case .cpu, .memory: "100%"
        case .temperature: "100°"
        case .network: "888 bytes/s"
        }
    }
}

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @AppStorage("menuBarFigures") private var stored = MenuBarFigure.defaultChoice
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let reading = model.health.reading
        let figures = MenuBarFigure.shown(freeBytes: reading.diskFree, chosen: MenuBarFigure.chosen(stored))
        Image(nsImage: Self.render(figures, reading))
            .onAppear {
                model.openMainWindow = {
                    openWindow(id: "main")
                    NSApp.activate()
                }
            }
    }

    /// Drawn as one image with a fixed column per figure. A text label grows and shrinks as numbers gain digits,
    /// which shoves every menu bar item to its left.
    private static func render(_ figures: [MenuBarFigure], _ reading: HealthReading) -> NSImage {
        let content = HStack(spacing: 5) {
            Image(systemName: figures.contains(.freeSpace) ? "exclamationmark.triangle.fill" : "sparkles")
                .font(.system(size: 13))
            ForEach(figures) { figure in
                VStack(spacing: -1) {
                    Text(figure.caption).font(.system(size: 8, weight: .semibold)).tracking(0.3)
                    ZStack {
                        Text(figure.widest).hidden()
                        Text(figure.value(reading))
                    }
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                }
            }
        }
        .frame(height: 22)
        .foregroundStyle(.black)
        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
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
    @AppStorage("menuBarFigures") private var stored = MenuBarFigure.defaultChoice
    @AppStorage("startAtLogin") private var startAtLogin = true

    private func figureBinding(_ figure: MenuBarFigure) -> Binding<Bool> {
        Binding {
            MenuBarFigure.chosen(stored).contains(figure)
        } set: { on in
            let chosen = MenuBarFigure.chosen(stored)
            stored = (on ? chosen + [figure] : chosen.filter { $0 != figure }).map(\.rawValue).joined(separator: ",")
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
            LabeledContent("Menu bar") {
                VStack(alignment: .leading) {
                    ForEach(MenuBarFigure.optional) { figure in
                        Toggle(figure.title, isOn: figureBinding(figure))
                    }
                    Text("Processor always shows. Free space appears when under \(Bytes.string(Housekeeping.lowSpace)).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Toggle("Start Tidy when you log in", isOn: $startAtLogin)
                .onChange(of: startAtLogin) { LoginItem.refresh() }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize()
    }
}
