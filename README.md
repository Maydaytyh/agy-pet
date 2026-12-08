# 🐾 AgyPet

**A lightweight native macOS desktop companion pet for [Google Antigravity](https://antigravity.google).**

[中文文档](./README.zh-CN.md)

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-blue?logo=apple)](https://github.com/Maydaytyh/agy-pet/releases)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-brightgreen)](#architecture)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](./LICENSE)

When running multiple parallel conversations in Google Antigravity on macOS, clicking the native system notification brings the app to the front—but often doesn't jump to the exact conversation that finished.

**AgyPet** solves this with a tiny (~290 KB), zero-dependency floating desktop pet that tracks your running and completed Antigravity sessions in real time and jumps **straight into the exact `conversationId` in one click—with zero search-box flicker**.

---

## ✨ Features

- **Live Session Pills Underneath the Pet**:
  - **Working**: Displays a sleek frosted-glass pill with a spinning cyan loader and the conversation title as soon as an agent starts working. Supports multiple concurrent conversations stacked cleanly.
  - **Completed / Error**: Turns into a crisp green checkmark `✓` (or coral `!` on error), plays a subtle chime, and gives the cat a celebratory bounce + unread count badge.
  - **Click to Jump & Dismiss**: Clicking a completed pill (or the cat) instantly switches Antigravity straight to that exact conversation and dismisses the pill.
- **Zero-Modal Instant Jump (by exact `conversationId`)**:
  - Uses macOS Accessibility (`AXUIElement`) to locate the exact `/c/<conversationId>` sidebar link in Antigravity and press it natively—**no `Cmd + K` modal flash, no clipboard interference, and 100% accurate even when two chats share the same title**.
  - Automatically enriches pill labels with Antigravity's real sidebar conversation titles.
  - Gracefully falls back to an adaptive fast `Cmd + K` search if your sidebar is collapsed.
- **Native macOS Polish**:
  - Draggable across single or multi-monitor setups (remembers exact screen coordinates; flips session pills above the pet if placed near the bottom edge).
  - Auto-localized English & Simplified Chinese UI (`Locale.preferredLanguages`).
  - Native **Launch at Login** (`SMAppService`), **Mute/Unmute**, **Hide to Menu Bar**, and **Recent 8 Conversations** right-click menu.
  - Zero third-party dependencies: pure Swift (`Cocoa` + `ApplicationServices` + `ServiceManagement`) + Python 3 stdlib hook.

---

## 🚀 Quick Start

### Requirements
- macOS 14.0+ (Apple Silicon or Intel)
- Xcode Command Line Tools (`xcode-select --install`)
- [Google Antigravity](https://antigravity.google) Desktop App

### Install in One Command

```bash
git clone https://github.com/Maydaytyh/agy-pet.git
cd agy-pet
make install
```

What `make install` does:
1. Compiles `AgyPet.app` (including a procedurally generated `AppIcon.icns`) into `~/Applications/AgyPet.app`.
2. Installs `hooks/pet-hook.py` to `~/.gemini/config/hooks/pet-hook.py`.
3. **Safely merges** the `"agy-pet"` entry (`PreInvocation` + `Stop`) into `~/.gemini/config/hooks.json` without overwriting any of your existing hooks.
4. Launches `AgyPet.app`.

### One-Time Accessibility Permission (for Instant Click-to-Jump)

1. Right-click the floating cat (or click `🐾` in the top menu bar) and select **`⚠️ Enable One-Click Jump (Accessibility…)`**.
2. Drag `AgyPet.app` into **System Settings → Privacy & Security → Accessibility** and toggle it **On**.
3. If `AgyPet` was already running, restart it once (`pkill -x AgyPet && open ~/Applications/AgyPet.app`).

> **Tip for developers modifying the code:** Run `make sign-setup` once to create a local self-signed Code Signing certificate (`AgyPet Local Dev`) in your login keychain. Future `make install` rebuilds will keep your Accessibility permission permanently without re-authorizing!

---

## 🛠 Architecture

```text
Antigravity App
  │  PreInvocation / Stop hooks (~/.gemini/config/hooks.json)
  ▼
~/.gemini/config/hooks/pet-hook.py  (Python 3 stdlib, <5ms, atomic JSON write)
  │  writes ~/.gemini/config/hooks/pet-state.json
  ▼
AgyPet.app  (Native Swift / AppKit, kernel kqueue watcher — 0% idle CPU)
  │  on click: finds exact AXLink (/c/<conversationId>) in Antigravity sidebar
  ▼
AXUIElementPerformAction(link, kAXPressAction)  ──▶  Zero-flicker instant switch!
```

### Repository Layout

```text
agy-pet/
├── Sources/
│   ├── Models.swift          # State/prefs models & EN/zh-CN localization
│   ├── Jumper.swift          # Exact-ID AXLink sidebar press + fast Cmd+K fallback
│   ├── PetView.swift         # Vector Cosmic Cat pet animation & drag/click handling
│   ├── SessionPillView.swift # Frosted-glass live session pills (spinner / ✓ / !)
│   ├── AppDelegate.swift     # Floating panels, kqueue watcher, menu bar & SMAppService
│   └── main.swift            # App entry point
├── hooks/
│   └── pet-hook.py           # Antigravity PreInvocation & Stop hook bridge
├── scripts/
│   ├── build.sh              # Compiles arm64 / x86_64 / universal .app + AppIcon.icns
│   ├── generate-icon.swift   # CoreGraphics AppIcon.iconset renderer
│   ├── install.sh            # Safe installer (merges hooks.json)
│   ├── uninstall.sh          # Clean uninstaller (preserves other hooks)
│   └── setup-signing.sh      # Optional local self-signed dev certificate helper
├── tests/
│   └── test_pet_hook.py      # Unit tests for hook lifecycle & query extraction
└── Makefile
```

---

## ⚙️ Optional Configuration

To open conversations in [Antigravity Remote Control](https://antigravity.google/docs/remote-control) instead of the desktop window, create `~/.gemini/config/hooks/notify-config.json`:

```json
{
  "remoteInstanceId": "<your-instance-id>"
}
```

### Useful Commands

```bash
make test         # Run Python hook unit tests
make build        # Build dist/AgyPet.app for current architecture
make universal    # Build Universal Binary (arm64 + x86_64) in dist/AgyPet.app
make sign-setup   # Create local code-signing cert (keeps Accessibility across rebuilds)
make uninstall    # Stop AgyPet and cleanly remove app + hook entry
```

---

## 📄 License

[MIT](./LICENSE)
