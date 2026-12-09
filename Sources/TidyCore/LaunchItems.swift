import Foundation

public struct LaunchItem: Identifiable, Hashable, Sendable {
    public enum Scope: Sendable, CaseIterable {
        /// In the user's Library. Tidy can turn these on and off.
        case user
        /// In /Library. Changing these needs an administrator, so Tidy only shows them.
        case systemAgent
        case systemDaemon

        var folder: String {
            switch self {
            case .user: "Library/LaunchAgents"
            case .systemAgent: "/Library/LaunchAgents"
            case .systemDaemon: "/Library/LaunchDaemons"
            }
        }
    }

    public var id: URL { url }
    public let url: URL
    public let label: String
    public let program: String?
    public let scope: Scope
    public let isEnabled: Bool
    public let isRunning: Bool

    /// The app or tool the item starts, for showing an icon and a readable name.
    public var programName: String {
        guard let program else { return label }
        if let app = program.range(of: ".app/") {
            return ((String(program[..<app.lowerBound]) as NSString).lastPathComponent)
        }
        return (program as NSString).lastPathComponent
    }

    public var appURL: URL? {
        guard let program, let app = program.range(of: ".app/") else { return nil }
        return URL(fileURLWithPath: String(program[..<app.lowerBound]) + ".app")
    }
}

public enum LaunchItems {
    public static func load(_ locations: Locations) -> [LaunchItem] {
        let disabled = disabledLabels()
        let running = runningLabels()
        return LaunchItem.Scope.allCases.flatMap { scope -> [LaunchItem] in
            let folder = scope == .user ? locations.inHome(scope.folder) : URL(fileURLWithPath: scope.folder)
            let plists = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "plist" }
            return plists.compactMap { url in
                guard let data = try? Data(contentsOf: url),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let label = plist["Label"] as? String else { return nil }
                let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first
                let disabledInPlist = plist["Disabled"] as? Bool ?? false
                let isEnabled = scope == .user ? !(disabled[label] ?? disabledInPlist) : !disabledInPlist
                return LaunchItem(url: url, label: label, program: program, scope: scope, isEnabled: isEnabled, isRunning: running.contains(label))
            }
        }
        .sorted { $0.programName.localizedCaseInsensitiveCompare($1.programName) == .orderedAscending }
    }

    /// Turns a user agent on or off for this and future logins, the same way `launchctl enable` and `disable` do.
    public static func setEnabled(_ item: LaunchItem, _ enabled: Bool) throws {
        precondition(item.scope == .user, "Only the user's own launch agents can be changed without an administrator.")
        let domain = "gui/\(getuid())"
        if enabled {
            try launchctl(["enable", "\(domain)/\(item.label)"])
            _ = try? launchctl(["bootstrap", domain, item.url.path])
        } else {
            try launchctl(["disable", "\(domain)/\(item.label)"])
            _ = try? launchctl(["bootout", domain, item.url.path])
        }
    }

    static func disabledLabels() -> [String: Bool] {
        guard let output = try? launchctl(["print-disabled", "gui/\(getuid())"]) else { return [:] }
        var result: [String: Bool] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.components(separatedBy: "=>")
            guard parts.count == 2 else { continue }
            let label = parts[0].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let state = parts[1].trimmingCharacters(in: .whitespaces)
            result[label] = state == "disabled" || state == "true"
        }
        return result
    }

    static func runningLabels() -> Set<String> {
        guard let output = try? launchctl(["list"]) else { return [] }
        return Set(output.split(separator: "\n").dropFirst().compactMap { line in
            let columns = line.split(separator: "\t")
            guard columns.count == 3, columns[0] != "-" else { return nil }
            return String(columns[2])
        })
    }

    @discardableResult
    static func launchctl(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "launchctl", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: output.trimmingCharacters(in: .whitespacesAndNewlines)])
        }
        return output
    }
}
