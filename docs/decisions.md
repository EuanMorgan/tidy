# Tidy decisions

Tidy is a simple way to keep up with a Mac's health and storage. These decisions were settled before building.

1. Native SwiftUI app for macOS 26 or later, using Liquid Glass. Built with Swift Package Manager.
2. Modules in v1: Smart Scan, System Junk, Trash, Large and Old Files, Duplicates, Uninstaller, Space Lens, Startup Items (launch agents), and a menu bar monitor for CPU, memory, disk and battery. Malware removal, an app updater, browser privacy wiping and admin maintenance scripts are out.
3. Caches, logs and build data are deleted permanently. The user's own files (large files, duplicates, uninstalled apps and their leftovers) go to the Trash.
4. No privileged helper. Tidy works in the user's home folder and asks for Full Disk Access.
5. No App Sandbox. The app is ad-hoc signed and `scripts/build-app.sh --install` copies it to `/Applications`.
6. Name is Tidy. Two looks ship as a setting so the user can compare them: Midnight (always dark, deep ink with a glow in each module's colour) and System (follows light or dark mode).
7. Hands-off build. Git commits at each verified step on `main`, with no PRs. The repo is public at github.com/EuanMorgan/tidy.

## Added during the build

8. A Developer module, asked for mid-build. It finds git worktrees, dependency and build folders (node_modules, Rust target, Swift .build, Python virtual environments, Pods, Gradle build), developer caches, and simulators whose runtime is gone.
9. A worktree is ticked only when it has been idle for 30 days and nothing in it would be lost. Tidy asks git right before removing it, and git itself refuses one with uncommitted work. A worktree whose only extra files are ignored ones such as `.env` goes to the Trash instead of being deleted, and is never ticked. Locked worktrees, commits on no branch, skipped change tracking and submodules block removal.
10. A build folder counts only when its project file sits beside it, it isn't a checkout, and git tracks nothing inside it.
11. Large Files and Duplicates leave git repositories out, so they never offer a file git tracks.
12. Launch options for checks and demos: `-TidyHome <path>` points every scan at a fixture home, `-TidyModule <name>` opens a module, `-TidyAutoScan YES` scans on open, `-TidyAutoClean YES` cleans the ticked items when a scan finishes, and `-look midnight|system` picks the look. `scripts/e2e.sh` uses them, because macOS won't let a background-launched app take focus for a click.

## Round two: easy to see, mostly automatic, full health

13. One screen. Opening Tidy shows health, free space, one "ready to clean" total and a **Tidy up** button, with the last scan already done. The modules sit behind **Details** (the sidebar is hidden until asked for).
14. Automatic cleaning covers only things that rebuild themselves: app caches, logs, Xcode build data, package manager caches, and build folders in projects untouched for 30 days whose contents a lockfile pins (node_modules with a lockfile, JavaScript build caches, Rust target with Cargo.lock, Swift .build with Package.resolved). Python environments, CocoaPods and Gradle folders only go when the user ticks them. Anything changed in the last day waits. Worktrees, simulators, old downloads, Mail attachments, duplicates, large files, the Trash and apps always wait for the user.
15. Tidy starts at login as a menu bar item with no window and no Dock icon. Opening it from Finder or the menu bar shows the window. Only one copy runs; a second copy hands over and quits. The menu bar item can't be hidden, since it is how the app is reached.
16. Fans are read only. On this M4 MacBook Pro Tidy reads the fan and temperatures without admin rights, and a fan write returns "not privileged". There is no privileged helper (decision 4 stands).
17. Health covers CPU load per core with the busiest apps, GPU load, memory in use with pressure and swap, temperatures (CPU, GPU, battery, SSD) and fan speed, disk space with read and write speed, network upload and download speed, and battery charge, health, cycles, power draw and time left. Each is one small card on the home screen with detail one click away.
18. The menu bar shows the icon and CPU use, each figure as a small caption over its number in a column wide enough for its largest value, so the item never changes width. Memory and temperature show too and can be turned off in Settings, and network can be turned on. Free space appears, with a warning icon in place of the sparkles, only when it drops under 20 GB, the same line that starts an automatic clean. Clicking opens one panel with the whole picture and **Tidy up**.
19. Automatic cleaning runs once a day when the Mac is idle and plugged in, and straight away when free space drops below 20 GB (at most once an hour).
20. Routine cleans send no notification. The panel shows a line such as "Cleaned 4.2 GB this morning". A notification goes out only when free space is under 20 GB after a clean, memory pressure is red for 5 minutes, or the CPU is over 95°C for 5 minutes.
21. `-TidyAutoScan YES` and a fixture home (`-TidyHome`) also switch the scheduled clean off, so screenshot and test runs never clean the real home folder on their own. `-TidyBackground YES` is what the login agent passes, and it opens no window.
22. The heat alert uses macOS's own thermal state, not a temperature. On this M4 the CPU sensor reads 90 to 110°C under ordinary load, so a 95°C rule would fire during every long build. Tidy notifies when macOS reports "serious" or worse, which means it is slowing the chip, for 5 minutes.

## Round three: true sizes and the whole disk

23. Sizes count a cloned file once. pnpm and other tools put the same package in many projects as copy-on-write clones, which each report their full size while holding one set of blocks. A scan splits a cloned file's space evenly between the copies it saw. In the Developer module a file with a copy the scan never saw counts for nothing, because removing the folder leaves that copy holding the space. An edited clone still counts in full, since macOS reports how much of it is shared only at a cost that nearly doubles scan time.
24. Space Lens maps the whole disk by default, with the home folder and any chosen folder as the other choices. The map of the disk ends with one line for what is in use but not in it: macOS's swap, recovery and startup volumes, snapshots, and folders macOS doesn't let Tidy read.
25. Deleting a folder runs on eight threads and the cleaning screen counts items as they go. Worktrees still go one at a time through `git worktree remove`, which does its own checks.
26. The app is signed with a self-signed certificate, "Tidy Local Signing", which `scripts/make-signing-cert.sh` adds to the login keychain. This replaces the ad-hoc signing in decision 5. macOS ties Full Disk Access to the signature, and an ad-hoc signature changes with every build, so each install lost the access. Without the certificate the build falls back to ad-hoc signing.
