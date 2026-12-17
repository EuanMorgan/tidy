import AppKit
import SwiftUI
import TidyCore

/// Runs a background scan and polls its reporter so the UI shows live progress without a flood of updates.
@MainActor
func runScan<Result: Sendable>(
    onProgress: @escaping @MainActor (ScanReporter.Snapshot) -> Void,
    _ work: @escaping @Sendable (ScanReporter) async -> Result
) async -> Result {
    let reporter = ScanReporter()
    let task = Task.detached(priority: .userInitiated) { await work(reporter) }
    let poller = Task {
        while !Task.isCancelled {
            onProgress(reporter.snapshot)
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
    let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    poller.cancel()
    onProgress(reporter.snapshot)
    return result
}

@MainActor @Observable
final class CleanupSession {
    enum Phase {
        case idle
        case scanning
        case review([CleanupGroup])
        case cleaning
        case done(DisposalReport)
    }

    let kind: CleanupKind
    private(set) var phase: Phase = .idle
    private(set) var progress = ScanReporter.Snapshot()
    /// How many items the clean under way has to remove. `progress.filesVisited` counts the ones done.
    private(set) var cleaningTotal = 0
    var selection: Set<URL> = []
    private var scanTask: Task<Void, Never>?

    init(kind: CleanupKind) {
        self.kind = kind
    }

    var isReviewing: Bool {
        if case .review = phase { true } else { false }
    }

    var groups: [CleanupGroup] {
        if case .review(let groups) = phase { groups } else { [] }
    }

    /// What could be removed. A duplicate set's kept copy doesn't count.
    var foundBytes: Int64 { groups.flatMap { $0.keepsOne ? $0.groupSelection : $0.items }.outermost().reduce(0) { $0 + $1.size } }

    var selectedBytes: Int64 {
        groups.flatMap(\.items).filter { selection.contains($0.url) }.outermost().reduce(0) { $0 + $1.size }
    }

    func scan(_ locations: Locations) {
        scanTask?.cancel()
        let declined = Set(groups.flatMap(\.items).filter(\.isRecommended).map(\.url)).subtracting(selection)
        phase = .scanning
        progress = .init()
        let scan = kind.scan
        scanTask = Task {
            let groups = await runScan(onProgress: { self.progress = $0 }) { await scan(locations, $0) }
            guard !Task.isCancelled else { return }
            selection = Set(groups.flatMap(\.items).filter(\.isRecommended).map(\.url)).subtracting(declined)
            withAnimation(.smooth) { phase = .review(groups) }
        }
    }

    func cancel() {
        scanTask?.cancel()
        withAnimation(.smooth) { phase = .idle }
    }

    func clean(_ locations: Locations) {
        let chosen = selection
        let groups = groups
        cleaningTotal = Disposer.itemCount(groups, selection: chosen)
        progress = .init()
        withAnimation(.smooth) { phase = .cleaning }
        Task {
            let report = await runScan(onProgress: { self.progress = $0 }) { reporter in
                Disposer(locations: locations).clean(groups, selection: chosen, reporter: reporter)
            }
            selection = []
            withAnimation(.smooth) { phase = .done(report) }
        }
    }

    var cleaningDetail: String {
        guard cleaningTotal > 1 else { return "Removing the items you ticked." }
        return "Removed \(progress.filesVisited) of \(cleaningTotal) items, \(Bytes.string(progress.bytesFound)) so far."
    }

    func toggle(_ group: CleanupGroup) {
        let all = Set(group.items.map(\.url))
        if all.isDisjoint(with: selection) {
            selection.formUnion(group.groupSelection.map(\.url))
        } else {
            selection.subtract(all)
        }
    }
}

@MainActor @Observable
final class HealthMonitor {
    private(set) var reading = HealthReading()
    /// The last two minutes of readings, oldest first, for the charts.
    private(set) var history: [HealthReading] = []
    private let sampler = HealthSampler()
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
    }

    private func sample() {
        reading = sampler.sample()
        history = Array((history + [reading]).suffix(60))
    }
}

@MainActor @Observable
final class AppModel {
    let locations: Locations
    var selection: Module
    let health = HealthMonitor()
    let home = CleanupSession(kind: .home)
    let housekeeper = Housekeeper()
    let uninstaller = UninstallerModel()
    let spaceLens = SpaceLensModel()
    private var sessions: [Module: CleanupSession] = [:]
    var hasFullDiskAccess = FullDiskAccess.isGranted

    init() {
        let defaults = UserDefaults.standard
        locations = Locations.current(homeOverride: defaults.string(forKey: "TidyHome"))
        selection = defaults.string(forKey: "TidyModule").flatMap(Module.init(rawValue:)) ?? .dashboard
        health.start()
        home.scan(locations)
        if locations.isRealHome, !autoScan { housekeeper.start(model: self) }
    }

    /// True when launched at login by the background agent, which opens no window.
    var isBackgroundLaunch: Bool { UserDefaults.standard.bool(forKey: "TidyBackground") }

    var openMainWindow: (() -> Void)?

    /// Items the user unticked stay unticked across the refresh.
    func refreshHome() {
        switch home.phase {
        case .scanning, .cleaning: break
        default: home.scan(locations)
        }
    }

    /// True when launched with `-TidyAutoScan YES`, which starts each module's scan on open. Used for screenshots and demos,
    /// so it also turns the scheduled clean off.
    var autoScan: Bool { UserDefaults.standard.bool(forKey: "TidyAutoScan") }

    /// True when launched with `-TidyAutoClean YES`, which cleans the ticked items as soon as a scan finishes.
    /// scripts/e2e.sh uses it against a fixture home, since macOS won't let a background-launched app take focus for a click.
    var autoClean: Bool { UserDefaults.standard.bool(forKey: "TidyAutoClean") }

    func session(for module: Module) -> CleanupSession? {
        if let existing = sessions[module] { return existing }
        let minimum = Int64(UserDefaults.standard.object(forKey: "largeFileMinimumMB") as? Int ?? 100) * 1_000_000
        guard let kind = CleanupKind.forModule(module, largeFileMinimum: minimum) else { return nil }
        let session = CleanupSession(kind: kind)
        sessions[module] = session
        return session
    }

    func refreshAccess() {
        hasFullDiskAccess = FullDiskAccess.isGranted
    }

    static func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}
