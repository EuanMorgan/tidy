# Tidy decisions

Tidy is a simple way to keep up with a Mac's health and storage. These decisions were settled before building.

1. Native SwiftUI app for macOS 26 or later, using Liquid Glass. Built with Swift Package Manager.
2. Modules in v1: Smart Scan, System Junk, Trash, Large and Old Files, Duplicates, Uninstaller, Space Lens, Startup Items (launch agents), and a menu bar monitor for CPU, memory, disk and battery. Malware removal, an app updater, browser privacy wiping and admin maintenance scripts are out.
3. Caches, logs and build data are deleted permanently. The user's own files (large files, duplicates, uninstalled apps and their leftovers) go to the Trash.
4. No privileged helper. Tidy works in the user's home folder and asks for Full Disk Access.
5. No App Sandbox. The app is ad-hoc signed and `scripts/build-app.sh --install` copies it to `/Applications`.
6. Name is Tidy. Two looks ship as a setting so the user can compare them: Midnight (always dark, deep ink with a glow in each module's colour) and System (follows light or dark mode).
7. Hands-off build. Local git commits at each verified step on `main`, with no remote and no PRs.
