# Tidy

Tidy is a macOS app that cleans out caches, logs and build folders and shows the Mac's health on one screen.

[![Tidy promo video](promo/poster.png)](promo/tidy-promo.mp4)

## What it does

- Finds system junk, old caches, large and duplicate files, leftover app files, and developer build folders and Git worktrees.
- Shows CPU, memory, temperature, fans, battery, graphics, disk and network on the home screen.
- Puts CPU use in the menu bar, with memory and temperature as options. Free space appears there once it drops under 20 GB.
- Cleans once a day when the Mac is idle and plugged in. It only removes caches, logs and build folders that are safe to rebuild. Your files always wait for you to pick them.

## Build

Tidy needs macOS 26 and Xcode 26.

```sh
scripts/build-app.sh --install   # builds Tidy.app and copies it to /Applications
swift test
```

Run `scripts/make-signing-cert.sh` once before the first build. It adds a self-signed certificate to your login keychain, and builds signed with it keep their Full Disk Access. Without it the app is ad-hoc signed, and macOS forgets the access after each rebuild.

[docs/decisions.md](docs/decisions.md) lists the design decisions.
