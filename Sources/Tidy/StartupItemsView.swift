import AppKit
import SwiftUI
import TidyCore

struct StartupItemsView: View {
    @Environment(AppModel.self) private var model
    @State private var items: [LaunchItem] = []
    @State private var error: String?
    private let palette = Module.startup.palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Startup Items")
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                        Text("\(items.filter(\.isEnabled).count) of \(items.count) background items start when you log in.")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Login Items in Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
                    }
                    .buttonStyle(.glass)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                section("Yours", detail: "Helpers installed for your account. Turning one off stops it at your next login and now.", scope: [.user])
                section("All users", detail: "Installed for everyone on this Mac. Changing these needs an administrator, so Tidy shows them for reference.", scope: [.systemAgent, .systemDaemon])
            }
            .padding(32)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .task { reload() }
    }

    private func reload() {
        let locations = model.locations
        Task {
            let loaded = await Task.detached { LaunchItems.load(locations) }.value
            withAnimation(.smooth) { items = loaded }
        }
    }

    @ViewBuilder
    private func section(_ title: String, detail: String, scope: Set<LaunchItem.Scope>) -> some View {
        let shown = items.filter { scope.contains($0.scope) }
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title3.weight(.semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary)
                GlassCard(padding: 6, cornerRadius: 20) {
                    VStack(spacing: 0) {
                        ForEach(shown) { item in
                            LaunchItemRow(item: item, palette: palette) { enabled in
                                do {
                                    try LaunchItems.setEnabled(item, enabled)
                                    error = nil
                                } catch {
                                    self.error = "Couldn't change \(item.label): \(error.localizedDescription)"
                                }
                                reload()
                            }
                            if item != shown.last { Divider().padding(.leading, 58) }
                        }
                    }
                }
            }
        }
    }
}

private struct LaunchItemRow: View {
    let item: LaunchItem
    let palette: Palette
    let setEnabled: @MainActor @Sendable (Bool) -> Void

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let app = item.appURL {
                    FileIcon(url: app, size: 32)
                } else {
                    Image(systemName: "gearshape.2")
                        .font(.system(size: 18))
                        .foregroundStyle(palette.gradient)
                        .frame(width: 32, height: 32)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.programName).font(.body.weight(.medium))
                    if item.isRunning {
                        Circle().fill(.green).frame(width: 6, height: 6)
                            .help("Running now")
                    }
                }
                Text(item.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("Show in Finder", systemImage: "magnifyingglass") { revealInFinder(item.url) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            if item.scope == .user {
                Toggle("Enabled", isOn: Binding(get: { item.isEnabled }, set: setEnabled))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.end)
            } else {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.tertiary)
                    .help("Needs an administrator")
                Text(item.isEnabled ? "On" : "Off")
                    .foregroundStyle(.secondary)
                    .frame(width: 30)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}
