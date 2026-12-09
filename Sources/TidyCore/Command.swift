import Foundation

enum Command {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @discardableResult
    static func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw Failure(message: output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return output
    }

    @discardableResult
    static func git(_ arguments: [String]) throws -> String {
        try run(gitPath, arguments)
    }

    /// `/usr/bin/git` is a stub that looks up the real git on every call, which costs more than a short git command.
    private static let gitPath: String = {
        let found = (try? run("/usr/bin/xcrun", ["-f", "git"]))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return FileManager.default.isExecutableFile(atPath: found) ? found : "/usr/bin/git"
    }()
}
