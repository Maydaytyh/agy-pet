# 🐾 AgyPet

**An unofficial, lightweight native macOS desktop companion pet for [Google Antigravity](https://antigravity.google).**

[中文文档](./README.zh-CN.md)

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-blue?logo=apple)](https://github.com/Maydaytyh/agy-pet/releases)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-brightgreen)](#architecture)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](./LICENSE)

<p align="center">
  <img src="./assets/agypet-promo.gif" alt="AgyPet Demo" width="800" />
</p>

> **Disclaimer:** AgyPet is an unofficial community project and is **not** affiliated with, endorsed by, or supported by Google. It integrates with Google Antigravity's documented Hooks interface and reads Antigravity's macOS Accessibility tree (and optional local `ConversationService` when exposed), which may change in future Antigravity updates.

When running multiple parallel conversations in Google Antigravity on macOS, clicking the native system notification brings the app to the front—but often doesn't jump to the exact conversation that finished.

**AgyPet** adds a tiny, zero-dependency floating desktop pet that tracks running and completed Antigravity sessions in real time and jumps straight to the target `conversationId` in one click.

---

## ✨ Features

- **Live Session Pills Underneath the Pet**:
  - **Working**: Displays a frosted-glass pill with a spinning cyan loader and conversation title while an agent is active (supports multiple concurrent sessions stacked cleanly).
  - **Completed / Error**: Switches to a crisp green checkmark `✓` (or coral `!` on error), plays a subtle chime, and bounces the cat with an unread badge.
  - **Click to Jump & Dismiss**: Clicking a completed pill (or the cat) switches Antigravity to that conversation and dismisses the pill.
- **Exact-ID Direct Sidebar Jump (Primary Path)**:
  - Uses macOS Accessibility (`AXUIElement`) to locate the exact `/c/<conversationId>` `AXLink` in Antigravity's sidebar and invoke `kAXPressAction`—no `Cmd + K` search popup, no clipboard touch, and immune to duplicate conversation titles.
  - Automatically syncs Antigravity's real sidebar titles onto the session pills.
  - **Safe `Cmd + K` Fallback**: Only when the sidebar is collapsed or the conversation is hidden inside a collapsed project, AgyPet falls back to a strictly guarded `Cmd + K` search (verifying Antigravity is frontmost before every keystroke, targeting Antigravity's PID directly, and preserving all pasteboard types with `TransientType` / `ConcealedType` markers).
- **Native macOS Polish**:
  - Single-writer state design (`pet-state.json` written only by the hook; `pet-ui.json` written only by the app) prevents race conditions.
  - Multi-monitor aware (handles display connect/disconnect; flips pills above the pet near the bottom screen edge).
  - Auto-localized English & Simplified Chinese UI, native **Launch at Login** (`SMAppService`), reduced idle animation rate (~10fps, paused automatically when hidden or occluded), and zero third-party dependencies.

---

## 🚀 Quick Start

### ⚡ Let Your Agent Install It

Just paste this sentence into Antigravity (or any macOS coding agent):

```text
Install AgyPet for me from https://github.com/Maydaytyh/agy-pet by cloning the repo and running `make install`, then guide me through enabling Accessibility permission for `~/Applications/AgyPet.app`.
```

### Requirements
- macOS 14.0+ (Tested on Apple Silicon; Intel `x86_64` is compiled in CI but currently untested on physical Intel hardware)
- Xcode Command Line Tools (`xcode-select --install`) — required for `/usr/bin/python3` (used by the hook and installer) and for building from source
- [Google Antigravity](https://antigravity.google) Desktop App

### Option A: Build & Install from Source (Recommended)

```bash
git clone https://github.com/Maydaytyh/agy-pet.git
cd agy-pet
make install
```

What `make install` does:
1. Stops any running `AgyPet`, compiles `AgyPet.app` (with a procedurally generated `AppIcon.icns`), and installs it to `~/Applications/AgyPet.app`.
2. Installs `hooks/pet-hook.py` to `~/.gemini/config/hooks/pet-hook.py`.
3. **Atomically merges** `"agy-pet"` (`PreInvocation` + `Stop`) into `~/.gemini/config/hooks.json` without overwriting your other hooks.
4. Launches `AgyPet.app`.

### Option B: Install from a Prebuilt GitHub Release Zip

Because prebuilt CI releases are currently ad-hoc signed without an Apple Developer ID notarization:
1. Download and unzip `AgyPet-v*-macOS-universal.zip` from [Releases](https://github.com/Maydaytyh/agy-pet/releases).
2. Remove the browser quarantine attribute from the unzipped directory if macOS Gatekeeper blocks launch (verify the release archive comes from this repository before running):
   ```bash
   xattr -dr com.apple.quarantine ./AgyPet
   ```
3. Install the prebuilt app and hooks without compiling (still requires Xcode CLT for `/usr/bin/python3`):
   ```bash
   ./AgyPet/scripts/install.sh --from-app ./AgyPet/AgyPet.app
   ```

> **Note on ad-hoc signing:** macOS binds Accessibility permissions of ad-hoc signed apps to the binary's hash, so upgrading an ad-hoc build requires re-enabling Accessibility once. If you build locally, run `make sign-setup` once to create a local self-signed Code Signing certificate (`AgyPet Local Dev`) in your login keychain—future rebuilds will keep Accessibility permission permanently! (Note: this adds a local root code-signing cert to your login keychain; remove it anytime via `make sign-remove`.)

### One-Time Accessibility Permission

1. Right-click the floating cat (or click `🐾` in the top menu bar) and choose **`⚠️ Enable One-Click Jump (Accessibility…)`**.
2. Drag `AgyPet.app` into **System Settings → Privacy & Security → Accessibility** and enable the toggle.
3. If clicking still prompts for permission on your macOS version, restart `AgyPet` once (`pkill -x AgyPet && open ~/Applications/AgyPet.app`).

---

## 🛠 Architecture

```text
Antigravity App
  │  PreInvocation / Stop hooks (~/.gemini/config/hooks.json)
  ▼
~/.gemini/config/hooks/pet-hook.py  (Python 3 stdlib, atomic fsync+replace, 0600)
  │  single-writer -> ~/.gemini/config/hooks/pet-state.json
  ▼
AgyPet.app  (Native Swift / AppKit, kqueue watcher + read-only pet-state.json)
  │  UI state (dismissed / sidebar titles) -> ~/.gemini/config/hooks/pet-ui.json (0600)
  │  on click: locates exact AXLink (/c/<conversationId>) in Antigravity sidebar
  ▼
AXUIElementPerformAction(link, kAXPressAction)  ──▶  Zero-modal instant switch!
```

### Repository Layout

```text
agy-pet/
├── Sources/
│   ├── Models.swift          # Typed status/mood enums, tolerant decoding & EN/zh-CN L10n
│   ├── Jumper.swift          # Exact-ID AXLink sidebar press + hardened Cmd+K fallback
│   ├── PetView.swift         # Vector Cosmic Cat animation (auto-pauses when hidden/occluded)
│   ├── SessionPillView.swift # Frosted-glass live session pills (spinner / ✓ / !)
│   ├── AppDelegate.swift     # Floating panels, kqueue watcher, NSMenuDelegate & SMAppService
│   └── main.swift            # App entry point (+ --unregister-login-item support)
├── hooks/
│   └── pet-hook.py           # Antigravity PreInvocation & Stop hook bridge
├── scripts/
│   ├── build.sh              # Compiles arm64 / x86_64 / universal .app + AppIcon.icns
│   ├── generate-icon.swift   # CoreGraphics AppIcon.iconset renderer
│   ├── install.sh            # Safe installer (source build or --from-app, atomic hooks.json merge)
│   ├── uninstall.sh          # Clean uninstaller (unregisters Login Item, preserves other hooks)
│   ├── setup-signing.sh      # Optional local self-signed dev certificate helper
│   └── remove-signing.sh     # Removes the local dev certificate
├── tests/
│   └── test_pet_hook.py      # Unit tests (lifecycle, concurrency, lock timeout, corrupt JSON, subagent skip)
└── Makefile
```

---

## 🔒 Privacy & Local Data

- **100% Local**: AgyPet makes **zero external network requests** (unless you explicitly configure `remoteInstanceId` to open `https://antigravity.google.com/...` in your browser).
- **What it reads**:
  - Hook payloads from Antigravity (`conversationId`, `workspacePaths`, `lastUserInput`, and the first user prompt line of `transcriptPath` for fallback titles).
  - Antigravity's local Accessibility tree (only sidebar `AXLink` titles and `/c/<id>` links; note that querying Accessibility enables Chromium's `AXManualAccessibility` tree once per Antigravity process).
- **What it writes** (all stored locally with `0600` owner-only permissions):
  - `~/.gemini/config/hooks/pet-state.json` (written only by `pet-hook.py`)
  - `~/.gemini/config/hooks/pet-ui.json` (written only by `AgyPet.app`)
  - Window position, mute, and visibility preferences in standard macOS `UserDefaults`.

---

## ⚙️ Optional Configuration & Commands

To open conversations in [Antigravity Remote Control](https://antigravity.google/docs/remote-control) (`https://antigravity.google.com/r/<instance-id>?p=c%2F<conversation-id>`) instead of the desktop window, create `~/.gemini/config/hooks/notify-config.json`:

```json
{
  "remoteInstanceId": "<your-instance-id>"
}
```

```bash
make test         # Syntax checks + Python hook unit tests
make build        # Build dist/AgyPet.app for current architecture
make universal    # Build Universal Binary (arm64 + x86_64) in dist/AgyPet.app
make sign-setup   # Create local code-signing cert (keeps Accessibility across rebuilds)
make sign-remove  # Remove the local code-signing cert
make uninstall    # Unregister Login Item, stop AgyPet, and remove app + hook entry
```

---

## 🔧 Troubleshooting

- **No session pills appear**: Check `~/.gemini/config/hooks.json` contains the `"agy-pet"` entry and inspect `cat ~/.gemini/config/hooks/pet-state.json` after sending a prompt in Antigravity.
- **Clicking a pill shows the Accessibility prompt**: Verify `AgyPet.app` is toggled On under **System Settings → Privacy & Security → Accessibility**. If you upgraded an ad-hoc build, remove the old entry and re-add `AgyPet.app`, then restart it.
- **Clicking doesn't switch conversations**: Make sure Antigravity's left sidebar is open for zero-modal direct switching; when the sidebar is collapsed, AgyPet uses the `Cmd + K` fallback (requires Accessibility permission, QWERTY keyboard layout keycodes, and Antigravity frontmost).

---

## 📄 License

[MIT](./LICENSE)
