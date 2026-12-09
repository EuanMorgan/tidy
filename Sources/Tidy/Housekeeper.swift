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
    private(set) var isCleaning = false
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
        if memoryTight.update(reading.memoryPressure == .critical, at: .now) {
            notify("Memory is very tight", "Quitting an app you aren't using will speed your Mac up.")
        }
        if runningHot.update(reading.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue, at: .now) {
            notify("Your Mac has been running hot", "macOS has been slowing it down for 5 minutes. \(reading.topProcesses.first.map { "\($0.name) is the busiest app." } ?? "")")
        }
        ticks += 1
        guard ticks % 10 == 1, !isCleaning, reading.diskTotal > 0 else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let onPower = reading.battery?.isPluggedIn ?? true
        if Housekeeping.due(now: .now, lastClean: lastClean, freeBytes: reading.diskFree, idleSeconds: idle, onPower: onPower) != nil {
            clean(model)
        }
    }

    func clean(_ model: AppModel) {
        isCleaning = true
        let locations = model.locations
        Task {
            let report = await Task.detached(priority: .utility) {
                let groups = await Housekeeping.scan(locations, reporter: ScanReporter())
                return Disposer(locations: locations).clean(groups, selection: Housekeeping.automaticSelection(groups))
            }.value
            isCleaning = false
            lastClean = .now
            lastFreed = report.freedBytes
            UserDefaults.standard.set(lastClean, forKey: "lastAutoClean")
            UserDefaults.standard.set(Int(lastFreed), forKey: "lastAutoFreed")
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
        return lastFreed > 0 ? "Cleaned \(Bytes.string(lastFreed)) on its own \(when)." : "Checked on its own \(when). Nothing needed cleaning."
    }
}

@MainActor
enum LoginItem {
    static let service = SMAppService.agent(plistName: "dev.tidy.Tidy.background.plist")

    static var isEnabled: Bool { service.status == .enabled }

    static func set(_ enabled: Bool) {
        if enabled { try? service.register() } else { try? service.unregister() }
    }
}
