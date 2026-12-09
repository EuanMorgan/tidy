import AppKit
import CoreGraphics
import ServiceManagement
import SwiftUI
import TidyCore
import UserNotifications

/// Runs the scheduled clean, keeps the home screen's scan fresh, and sends the few notifications Tidy sends.
@MainActor @Observable
final class Housekeeper {
    private(set) var lastClean: Date? = UserDefaults.standard.object(forKey: "lastAutoClean") as? Date
    private(set) var lastFreed: Int64 = Int64(UserDefaults.standard.integer(forKey: "lastAutoFreed"))
    private(set) var lastFailures = UserDefaults.standard.integer(forKey: "lastAutoFailures")
    private(set) var isCleaning = false
    private var lastTick: Date?
    private var memoryTight = SustainedCondition(duration: 300)
    private var runningHot = SustainedCondition(duration: 300)
    private var lowSpaceNotified: Date?
    private var timer: Timer?
    private var ticks = 0

    func start(model: AppModel) {
        guard timer == nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self, weak model] _ in
            Task { @MainActor in
                guard let self, let model else { return }
                self.tick(model)
            }
        }
    }

    private func tick(_ model: AppModel) {
        let reading = model.health.reading
        // After sleep the two samples either side of the gap aren't five minutes of anything.
        if let lastTick, Date.now.timeIntervalSince(lastTick) > 90 {
            _ = memoryTight.update(false, at: .now)
            _ = runningHot.update(false, at: .now)
        }
        lastTick = .now
        if memoryTight.update(reading.memoryPressure == .critical, at: .now) {
            notify("Memory is very tight", "Quitting an app you aren't using will speed your Mac up.")
        }
        if runningHot.update(reading.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue, at: .now) {
            notify("Your Mac has been running hot", "macOS has been slowing it down for 5 minutes. \(reading.topProcesses.first.map { "\($0.name) is the busiest app." } ?? "")")
        }
        ticks += 1
        guard ticks % 10 == 1, !isCleaning, !isUserCleaning(model), dueNow(model) != nil else { return }
        clean(model)
    }

    private func isUserCleaning(_ model: AppModel) -> Bool {
        if case .cleaning = model.home.phase { true } else { false }
    }

    private func dueNow(_ model: AppModel) -> Housekeeping.Trigger? {
        let reading = model.health.reading
        guard reading.diskTotal > 0 else { return nil }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        return Housekeeping.due(now: .now, lastClean: lastClean, freeBytes: reading.diskFree, idleSeconds: idle, onPower: reading.battery?.isPluggedIn ?? true)
    }

    /// The scan can take a minute, so the conditions are checked again before anything is removed.
    func clean(_ model: AppModel) {
        isCleaning = true
        let locations = model.locations
        Task {
            defer { isCleaning = false }
            let groups = await Task.detached(priority: .utility) { await Housekeeping.scan(locations, reporter: ScanReporter()) }.value
            guard dueNow(model) != nil else { return }
            let selection = Housekeeping.automaticSelection(groups)
            let report = await Task.detached(priority: .utility) { Disposer(locations: locations).clean(groups, selection: selection) }.value
            lastClean = .now
            lastFreed = report.freedBytes
            lastFailures = report.failures.count
            UserDefaults.standard.set(lastClean, forKey: "lastAutoClean")
            UserDefaults.standard.set(Int(lastFreed), forKey: "lastAutoFreed")
            UserDefaults.standard.set(lastFailures, forKey: "lastAutoFailures")
            model.refreshHome()
            if let free = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
               free < Housekeeping.lowSpace, lowSpaceNotified.map({ Date.now.timeIntervalSince($0) > 86_400 }) ?? true {
                lowSpaceNotified = .now
                notify("Your disk is nearly full", "Tidy cleaned what it could on its own. Open it to see large files and old projects.")
            }
        }
    }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    var statusLine: String {
        guard let lastClean else { return "Tidy cleans caches, logs and old build folders on its own once a day." }
        let when = lastClean.formatted(.relative(presentation: .named))
        let failed = lastFailures > 0 ? " \(lastFailures) items couldn't be removed." : ""
        return (lastFreed > 0 ? "Cleaned \(Bytes.string(lastFreed)) on its own \(when)." : "Checked on its own \(when). Nothing needed cleaning.") + failed
    }
}

/// A plain launch agent in ~/Library/LaunchAgents. SMAppService pins its agent to the signature of the build that
/// registered it, and an ad-hoc signature changes with every build, so after an update macOS killed Tidy at login.
@MainActor
enum LoginItem {
    static let label = "dev.tidy.Tidy.login"
    static var plist: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents/\(label).plist") }

    /// Writes or removes the agent to match the setting, pointing at wherever this copy of Tidy now lives.
    static func refresh() {
        removeOldAgent()
        let wanted = UserDefaults.standard.object(forKey: "startAtLogin") as? Bool ?? true
        guard wanted, let executable = Bundle.main.executablePath else {
            try? FileManager.default.removeItem(at: plist)
            return
        }
        let agent: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable, "-TidyBackground", "YES"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
        ]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0),
              (try? Data(contentsOf: plist)) != data else { return }
        try? FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: plist)
    }

    private static func removeOldAgent() {
        guard !UserDefaults.standard.bool(forKey: "removedOldLoginAgent") else { return }
        try? SMAppService.agent(plistName: "dev.tidy.Tidy.background.plist").unregister()
        UserDefaults.standard.set(true, forKey: "removedOldLoginAgent")
    }
}
