# Tidy decisions

Tidy is a simple way to keep up with a Mac's health and storage. These decisions were settled before building.

1. Native SwiftUI app for macOS 26 or later, using Liquid Glass. Built with Swift Package Manager.
2. Modules in v1: Smart Scan, System Junk, Trash, Large and Old Files, Duplicates, Uninstaller, Space Lens, Startup Items (launch agents), and a menu bar monitor for CPU, memory, disk and battery. Malware removal, an app updater, browser privacy wiping and admin maintenance scripts are out.
3. Caches, logs and build data are deleted permanently. The user's own files (large files, duplicates, uninstalled apps and their leftovers) go to the Trash.
4. No privileged helper. Tidy works in the user's home folder and asks for Full Disk Access.
5. No App Sandbox. The app is ad-hoc signed and `scripts/build-app.sh --install` copies it to `/Applications`.
6. Name is Tidy. Two looks ship as a setting so the user can compare them: Midnight (always dark, deep ink with a glow in each module's colour) and System (follows light or dark mode).
7. Hands-off build. Local git commits at each verified step on `main`, with no remote and no PRs.

## Added during the build

8. A Developer module, asked for mid-build. It finds git worktrees, dependency and build folders (node_modules, Rust target, Swift .build, Python virtual environments, Pods, Gradle build), developer caches, and simulators whose runtime is gone.
9. A worktree is ticked only when it has been idle for 30 days and nothing in it would be lost. Tidy asks git right before removing it, and git itself refuses one with uncommitted work. A worktree whose only extra files are ignored ones such as `.env` goes to the Trash instead of being deleted, and is never ticked. Locked worktrees, commits on no branch, skipped change tracking and submodules block removal.
10. A build folder counts only when its project file sits beside it, it isn't a checkout, and git tracks nothing inside it.
11. Large Files and Duplicates leave git repositories out, so they never offer a file git tracks.
12. Launch options for checks and demos: `-TidyHome <path>` points every scan at a fixture home, `-TidyModule <name>` opens a module, `-TidyAutoScan YES` scans on open, `-TidyAutoClean YES` cleans the ticked items when a scan finishes, and `-look midnight|system` picks the look. `scripts/e2e.sh` uses them, because macOS won't let a background-launched app take focus for a click.
