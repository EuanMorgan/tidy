import AppKit
import SwiftUI
import TidyCore

@MainActor @Observable
final class UninstallerModel {
    enum SortOrder: String, CaseIterable {
        case name = "Name", size = "Size", lastUsed = "Last used"
    }

    private(set) var apps: [InstalledApp] = []
    private(set) var isLoading = false
    private(set) var progress = ScanReporter.Snapshot()
    var chosen: InstalledApp?
    private(set) var leftovers: [CleanupItem] = []
    var selection: Set<URL> = []
    private(set) var lastReport: DisposalReport?
    private(set) var isRemoving = false

    func load(_ locations: Locations) {
        guard !isLoading else { return }
        isLoading = true
        Task {
            apps = await runScan(onProgress: { [weak self] in self?.progress = $0 }) { AppCatalog.installedApps(locations, reporter: $0) }
            isLoading = false
        }
    }

    func choose(_ app: InstalledApp?, _ locations: Locations) {
        chosen = app
        lastReport = nil
        leftovers = []
        guard let app else { return }
        selection = [app.url]
        Task {
            let found = await Task.detached { AppCatalog.leftovers(for: app, locations) }.value
            guard chosen == app else { return }
            leftovers = found
            selection.formUnion(found.filter(\.isRecommended).map(\.url))
        }
    }

    var selectedBytes: Int64 {
        guard let chosen else { return 0 }
        return ([CleanupItem(url: chosen.url, size: chosen.size, isRecommended: true)] + leftovers)
            .filter { selection.contains($0.url) }
            .reduce(0) { $0 + $1.size }
    }

    func uninstall(_ locations: Locations) {
        guard let app = chosen else { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).forEach { $0.terminate() }
        let items = ([CleanupItem(url: app.url, name: app.name, size: app.size, isRecommended: true)] + leftovers).filter { selection.contains($0.url) }
        isRemoving = true
        Task {
            // Give a quitting app a moment to close its files before they move.
            try? await Task.sleep(for: .milliseconds(600))
            let report = await Task.detached { Disposer(locations: locations).dispose(items, as: .moveToTrash) }.value
            isRemoving = false
            lastReport = report
            if report.removed.contains(app.url) {
                withAnimation(.smooth) {
                    apps.removeAll { $0.url == app.url }
                    chosen = nil
                }
            }
        }
    }
}

struct UninstallerView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var sort: UninstallerModel.SortOrder = .name
    private let palette = Module.uninstaller.palette

    private var uninstaller: UninstallerModel { model.uninstaller }

    private var shownApps: [InstalledApp] {
        let filtered = search.isEmpty ? uninstaller.apps : uninstaller.apps.filter { $0.name.localizedCaseInsensitiveContains(search) }
        switch sort {
        case .name: return filtered
        case .size: return filtered.sorted { $0.size > $1.size }
        case .lastUsed: return filtered.sorted { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            appList
                .frame(width: 340)
            Divider().opacity(0.4)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { if uninstaller.apps.isEmpty { uninstaller.load(model.locations) } }
    }

    private var appList: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Uninstaller")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text(uninstaller.isLoading ? "Measuring apps… \(uninstaller.progress.filesVisited)" : "\(uninstaller.apps.count) apps, \(Bytes.string(uninstaller.apps.reduce(0) { $0 + $1.size }))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            HStack {
                TextField("Search apps", text: $search)
                    .textFieldStyle(.roundedBorder)
                Picker("Sort", selection: $sort) {
                    ForEach(UninstallerModel.SortOrder.allCases, id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden()
                .fixedSize()
            }
            if uninstaller.isLoading && uninstaller.apps.isEmpty {
                Spacer()
                ProgressView().frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(shownApps) { app in
                            AppRow(app: app, isChosen: uninstaller.chosen == app, palette: palette)
                                .onTapGesture { uninstaller.choose(app, model.locations) }
                        }
                    }
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 24)
    }

    @ViewBuilder private var detail: some View {
        if let app = uninstaller.chosen {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 10) {
                        FileIcon(url: app.url, size: 112)
                            .shadow(color: palette.end.opacity(0.4), radius: 24, y: 8)
                        Text(app.name)
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                        Text([app.version.map { "Version \($0)" }, app.lastUsed.map { "last opened \($0.relativeDescription)" }].compactMap { $0 }.joined(separator: ", "))
                            .foregroundStyle(.secondary)
                    }
                    GlassCard(padding: 6, cornerRadius: 20) {
                        VStack(spacing: 0) {
                            removalRow(url: app.url, title: "\(app.name).app", detail: "The app", size: app.size)
                            ForEach(uninstaller.leftovers) { item in
                                removalRow(url: item.url, title: item.url.lastPathComponent, detail: item.name.components(separatedBy: "/").first ?? "", size: item.size)
                            }
                        }
                    }
                    if let report = uninstaller.lastReport, !report.failures.isEmpty {
                        Label(report.failures.first?.reason ?? "", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    HStack(spacing: 14) {
                        Text(Bytes.string(uninstaller.selectedBytes))
                            .font(.system(.title2, design: .rounded, weight: .semibold))
                            .monospacedDigit()
                        Button(NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty ? "Uninstall" : "Quit and Uninstall") {
                            uninstaller.uninstall(model.locations)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(.orange)
                        .controlSize(.extraLarge)
                        .disabled(uninstaller.selection.isEmpty || uninstaller.isRemoving)
                    }
                    Text("Everything moves to the Trash, so you can put it back.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(32)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: 24) {
                ScanRing(palette: palette, mode: uninstaller.isLoading ? .working : .resting, diameter: 200) {
                    Image(systemName: Module.uninstaller.symbol)
                        .font(.system(size: 56, weight: .medium))
                        .foregroundStyle(palette.gradient)
                }
                Text(uninstaller.lastReport.map { "Moved \(Bytes.string($0.freedBytes)) to the Trash." } ?? "Choose an app")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text(Module.uninstaller.blurb)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func removalRow(url: URL, title: String, detail: String, size: Int64) -> some View {
        let isSelected = uninstaller.selection.contains(url)
        return HStack(spacing: 12) {
            SelectionMark(state: isSelected ? .all : .none, palette: palette)
            FileIcon(url: url, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(Bytes.string(size)).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelected { uninstaller.selection.remove(url) } else { uninstaller.selection.insert(url) }
        }
    }
}

private struct AppRow: View {
    let app: InstalledApp
    let isChosen: Bool
    let palette: Palette

    var body: some View {
        HStack(spacing: 12) {
            FileIcon(url: app.url, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.body.weight(.medium)).lineLimit(1)
                Text(app.lastUsed.map { "Opened \($0.relativeDescription)" } ?? "Never opened")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(Bytes.string(app.size))
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background {
            if isChosen {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(palette.end.opacity(0.18))
            }
        }
        .contentShape(Rectangle())
    }
}
