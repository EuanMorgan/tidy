import AppKit
import SwiftUI
import TidyCore

struct MenuBarLabel: View {
    let health: HealthMonitor

    var body: some View {
        let free = health.reading.diskTotal > 0 ? Double(health.reading.diskFree) / Double(health.reading.diskTotal) : 1
        Image(systemName: free < 0.1 ? "exclamationmark.circle" : "sparkles")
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
            if let battery = reading.battery {
                meter("Battery", symbol: "battery.75percent", value: Double(battery.percent) / 100, text: "\(battery.percent)%, health \(Int((battery.health * 100).rounded()))%", palette: Module.startup.palette)
            }
            Divider()
            HStack {
                Button("Open Tidy") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                .buttonStyle(.glassProminent)
                .tint(Module.dashboard.palette.end)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
            }
        }
        .padding(16)
        .frame(width: 300)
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

struct SettingsView: View {
    @AppStorage("look") private var look: Look = .system
    @AppStorage("largeFileMinimumMB") private var largeFileMinimumMB = 100
    @AppStorage("showMenuBarMonitor") private var showMenuBarMonitor = true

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
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize()
    }
}
