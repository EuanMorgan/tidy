import SwiftUI
import TidyCore

enum Module: String, CaseIterable, Identifiable {
    case dashboard, junk, trash, largeFiles, duplicates, developer, uninstaller, startup, spaceLens

    enum Section: String, CaseIterable {
        case overview = "Overview"
        case cleanup = "Cleanup"
        case apps = "Apps"
        case storage = "Storage"
    }

    var id: String { rawValue }

    var section: Section {
        switch self {
        case .dashboard: .overview
        case .junk, .trash, .largeFiles, .duplicates, .developer: .cleanup
        case .uninstaller, .startup: .apps
        case .spaceLens: .storage
        }
    }

    var title: String {
        switch self {
        case .dashboard: "My Mac"
        case .junk: "System Junk"
        case .trash: "Trash"
        case .largeFiles: "Large and Old Files"
        case .duplicates: "Duplicates"
        case .developer: "Developer"
        case .uninstaller: "Uninstaller"
        case .startup: "Startup Items"
        case .spaceLens: "Space Lens"
        }
    }

    var blurb: String {
        switch self {
        case .dashboard: "Health and storage at a glance."
        case .junk: "Caches, logs and build files that apps make and forget about."
        case .trash: "Files you've thrown away still take up space until the Trash is emptied."
        case .largeFiles: "Big files you may have forgotten, sorted by size."
        case .duplicates: "Identical copies of the same file, compared byte for byte."
        case .developer: "Old git worktrees, node_modules and build folders, Xcode data and package caches."
        case .uninstaller: "Remove apps along with the settings and caches they leave behind."
        case .startup: "Background helpers that start when you log in."
        case .spaceLens: "See what's taking up space, folder by folder."
        }
    }

    var symbol: String {
        switch self {
        case .dashboard: "gauge.with.needle"
        case .junk: "sparkles"
        case .trash: "trash"
        case .largeFiles: "doc.text.magnifyingglass"
        case .duplicates: "square.on.square"
        case .developer: "chevron.left.forwardslash.chevron.right"
        case .uninstaller: "xmark.app"
        case .startup: "power"
        case .spaceLens: "chart.pie"
        }
    }

    var palette: Palette {
        switch self {
        case .dashboard: Palette(start: Color(hex: 0x5EEAD4), end: Color(hex: 0x3B82F6))
        case .junk: Palette(start: Color(hex: 0xFF6B9A), end: Color(hex: 0xB44CF0))
        case .trash: Palette(start: Color(hex: 0x9BB3C9), end: Color(hex: 0x5B6B8C))
        case .largeFiles: Palette(start: Color(hex: 0xFFB347), end: Color(hex: 0xFF5E62))
        case .duplicates: Palette(start: Color(hex: 0xA78BFA), end: Color(hex: 0x6366F1))
        case .developer: Palette(start: Color(hex: 0x34D399), end: Color(hex: 0x0F766E))
        case .uninstaller: Palette(start: Color(hex: 0xFDE047), end: Color(hex: 0xF59E0B))
        case .startup: Palette(start: Color(hex: 0xA3E635), end: Color(hex: 0x16A34A))
        case .spaceLens: Palette(start: Color(hex: 0x22D3EE), end: Color(hex: 0xA855F7))
        }
    }
}

/// How a cleanup module finds its items and what its main button says.
struct CleanupKind: Sendable {
    let scan: @Sendable (Locations, ScanReporter) async -> [CleanupGroup]
    let scanLabel: String
    let actionLabel: String
    let doneLabel: String
    let emptyMessage: String

    static let smartScan = CleanupKind(
        scan: { JunkScanner.scanEverything($0, reporter: $1) + JunkScanner.scanTrash($0, reporter: $1) },
        scanLabel: "Run Smart Scan", actionLabel: "Clean", doneLabel: "Cleaned",
        emptyMessage: "No junk found. Your Mac is already tidy."
    )

    static func forModule(_ module: Module, largeFileMinimum: Int64) -> CleanupKind? {
        switch module {
        case .junk:
            CleanupKind(scan: { JunkScanner.scan($0, reporter: $1) }, scanLabel: "Scan for junk", actionLabel: "Clean", doneLabel: "Cleaned",
                        emptyMessage: "No junk found. Your Mac is already tidy.")
        case .trash:
            CleanupKind(scan: { JunkScanner.scanTrash($0, reporter: $1) }, scanLabel: "Check Trash", actionLabel: "Empty Trash", doneLabel: "Emptied",
                        emptyMessage: "The Trash is empty.")
        case .largeFiles:
            CleanupKind(scan: { LargeFileScanner.scan($0, minimumSize: largeFileMinimum, reporter: $1) }, scanLabel: "Find large files",
                        actionLabel: "Move to Trash", doneLabel: "Moved to Trash",
                        emptyMessage: "No files over \(Bytes.string(largeFileMinimum)) outside your Library.")
        case .duplicates:
            CleanupKind(scan: { DuplicateFinder.scan($0, minimumSize: 1 << 20, reporter: $1) }, scanLabel: "Find duplicates",
                        actionLabel: "Move to Trash", doneLabel: "Moved to Trash",
                        emptyMessage: "No duplicate files over 1 MB.")
        case .developer:
            CleanupKind(scan: { await DeveloperScanner.scan($0, reporter: $1) }, scanLabel: "Scan developer files", actionLabel: "Clean", doneLabel: "Cleaned",
                        emptyMessage: "No old worktrees, build folders or developer caches found.")
        case .dashboard, .uninstaller, .startup, .spaceLens:
            nil
        }
    }
}
