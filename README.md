<div align="center">

# GeminiFolders

**Native macOS Folders, Prefix Auto-Routing & 2-Keystroke Filing for Google's Official `Gemini.app`**

[English](README.md) · [简体中文](README.zh-CN.md) · [Architecture Notes](docs/ARCHITECTURE.md)

[![Platform](https://img.shields.io/badge/Platform-macOS%2015%2B%20(Apple%20Silicon)-111827?style=flat-square&logo=apple&logoColor=white)](https://github.com/codebyelvis/gemini-macos-folders)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![Dependencies](https://img.shields.io/badge/Dependencies-Zero-0ea5e9?style=flat-square)](Package.swift)
[![Privacy](https://img.shields.io/badge/Privacy-100%25%20Local%20%7C%200%20Network-10b981?style=flat-square)](#privacy--security-by-design)
[![License](https://img.shields.io/badge/License-MIT-6366f1?style=flat-square)](LICENSE)

</div>

---

Google's official macOS `Gemini.app` (`com.google.GeminiMacOS`) is a pure native **Swift + AppKit + SwiftUI + Metal + gRPC** application—not an Electron or browser wrapper—which means every Chrome folder extension (`Voyager`, `Ophel`, Userscripts) stops working the moment you switch to the desktop app. **GeminiFolders** is a zero-dependency Swift 6 macOS companion app that brings multi-level folders, keyword auto-routing, and **`⌃⌥F → ↵`** two-keystroke filing to native `Gemini.app` using macOS Accessibility and native Deep Links—with zero code injection, zero binary patching, and zero network traffic.

<p align="center">
  <img src="docs/assets/hud-preview.svg" alt="GeminiFolders macOS Sequoia HUD Preview" width="880" />
</p>

## Highlights

- **Two-Keystroke Filing (`⌃⌥F → ↵`)**: Press `⌃⌥F` while `Gemini.app` is frontmost. The floating Sequoia HUD captures your current conversation, pre-selects the matching folder via `match_prefix` rules (or your last-used folder), and files it on `Enter`.
- **Multi-Level Folders with Transactional Safety**: Nest subfolders freely. Moving folders checks ancestor chains inside `BEGIN IMMEDIATE` transactions to prevent cycles; deleting a folder atomically promotes its child folders and chats instead of wiping your bookmarks.
- **Dual-Channel Instant Opening (Recent + Off-Screen History)**: Switches visible sidebar chats in-place via `AXPress`, and seamlessly falls back to native `googlegemini://conversation/<id>` Deep Links when a historical thread has scrolled out of Gemini's virtualized sidebar or when the sidebar is collapsed.
- **Scoped Shortcut & Mini Chat Guard**: `⌃⌥F` mounts via Carbon `RegisterEventHotKey` *only* while `Gemini.app` is active (avoiding Cocoa's `⌥F` `moveWordForward:` conflict in text prompts). When `Option+Space` Mini Chat or Settings is focused, filing pauses automatically so you never misfile the background main window's chat.
- **Multi-Profile Workspaces & Portable JSON Backup**: Isolate `Work` and `Personal` folder trees under separate local profiles, and export or import your entire hierarchy as human-readable JSON.

---

## Quick Start

### Option 1 · Pre-built App (Recommended)

1. Download `GeminiFolders-v0.1.0-macos-arm64.zip` from [GitHub Releases](https://github.com/codebyelvis/gemini-macos-folders/releases).
2. Unzip and drag `GeminiFolders.app` into `/Applications`.
3. Because this open-source build is ad-hoc signed rather than Apple-notarized, clear the quarantine attribute once:
   ```bash
   xattr -cr /Applications/GeminiFolders.app
   ```
4. Launch `GeminiFolders.app` (it lives quietly in your macOS Menu Bar).
5. Grant **Accessibility** permission when prompted:
   `System Settings → Privacy & Security → Accessibility → enable GeminiFolders`.
6. Focus `Gemini.app` and press **`⌃⌥F`**.

### Option 2 · Build from Source (~10 seconds, CLT-Only Friendly)

Requires **macOS 15+** and **Xcode Command Line Tools** (`swift 6.0+`). No full Xcode download or third-party dependencies needed:

```bash
git clone https://github.com/codebyelvis/gemini-macos-folders.git
cd gemini-macos-folders

# Run the unit test suite (SQLite invariants, prefix routing, geometry)
make test

# Build release bundle and copy to /Applications/GeminiFolders.app
make install
```

Or build into `dist/GeminiFolders.app` without installing:

```bash
make app
```

---

## How It Works Under the Hood

Most macOS companion utilities either fragilely click pixel coordinates or inject dylibs that break code signing. `GeminiFolders` was engineered from empirical inspection of `com.google.GeminiMacOS` (v1.159+):

<p align="center">
  <img src="docs/assets/architecture-flow.svg" alt="GeminiFolders Dual-Channel Architecture" width="900" />
</p>

1. **Reliable Main-Window & Scoped Sidebar Discovery**:
   - `AXWindows` can return empty or include Settings / Mini Chat windows; `GeminiAXClient` queries `AXMainWindow` and verifies the structural marker `sidebar_toggle` (which persists even when the sidebar is collapsed).
   - Traversal is strictly confined to `AXSplitGroup → Sidebar AXGroup → AXScrollArea → AXOutline` and **never enters the right-hand chat transcript pane**.
2. **Real-World Accessibility Quirks Handled Explicitly**:
   - **Title lives in `AXDescription`, not `AXTitle`**: Each sidebar row exposes `AXIdentifier = "sidebar.conversation.c_<16hex>"` with the clean thread title in `AXDescription` (`AXTitle` is omitted).
   - **`AXOutline.AXSelectedRows` is always `0`**: Active selection is determined by inspecting `AXSelected == true` on each `AXButton` (requiring a unique match of `1`).
   - **`AXPress` returns `-25200` on SwiftUI outline buttons**: SwiftUI-bridged outline buttons often return `AXError.failure` (`-25200`) even when the switch succeeds in-place. `ConversationOpener` verifies whether `AXSelected` transitioned to the target ID before deciding whether to fall back.
3. **Dual-ID Resolution (`ZCHATUUID` vs `ZROBINCONVERSATIONID`)**:
   - Gemini's local SwiftData cache (`ChatInfo2.store`) maintains two ID columns in `ZCHATINFOSTOREDMODEL`: `ZCHATUUID` (100% matching `AXIdentifier`) and `ZROBINCONVERSATIONID` (which diverges on ~15% of threads and can be `NULL`).
   - When you file a chat, `RobinIDResolver` performs a single on-demand read-only point lookup (`SQLITE_OPEN_READONLY | SQLITE_OPEN_URI` with `?immutable=1`) for `ZROBINCONVERSATIONID`—never locking Gemini's WAL and never touching encrypted Protobuf columns.
   - When opening an off-screen historical chat or when the sidebar is collapsed, `ConversationOpener` routes in-place via `googlegemini://conversation/<chat_id>` and falls back to `googlegemini://conversation/<robin_id>` if distinct and needed.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the complete technical write-up.

---

## Privacy & Security by Design

| Capability / Surface | GeminiFolders Behavior |
| --- | --- |
| **System Permissions** | **Accessibility only** (`AXIsProcessTrusted`) |
| **Network Traffic** | **`0 KB`** — completely offline, no telemetry, no update pings |
| **Input Monitoring Permission** | **Not required** — uses Carbon `RegisterEventHotKey` scoped to `Gemini.app` |
| **Full Disk Access** | **Not required** |
| **Chat Message Bodies** | **Never read** — right-hand transcript AX subtree is never traversed |
| **Encrypted Cache / Keychain / Cookies** | **Never touched** — `ZENCRYPTEDPROTOBYTES`, OAuth tokens, and Keychain are strictly off-limits |
| **Host `Gemini.app` Binary & Signature** | **Untouched** — Google's code signature, Hardened Runtime, and auto-updates remain intact |
| **Local Data Location** | `~/Library/Application Support/GeminiFolders/folders.sqlite` (plain local SQLite + JSON export) |

---

## Keyboard Workflow & Power Features

### Shortcut Reference

| Shortcut | Action |
| --- | --- |
| `⌃⌥F` | Toggle floating Folders HUD while `Gemini.app` is frontmost (customizable in Settings) |
| `Enter` (`↵`) | File active chat into auto-matched / suggested folder (when hero card is focused), or open highlighted chat / toggle folder |
| `⌥ + Enter` | File active chat directly into whichever folder row is currently highlighted |
| `↑` / `↓` | Move between the Current Chat filing card, folders, and conversations |
| `←` / `→` | Collapse or expand the highlighted folder |
| `⌘N` | Create a new folder (with Emoji icon, parent folder, and `match_prefix` rules) |
| `⌘R` | Edit highlighted folder or rename local display title of a conversation |
| `Esc` | Clear search query, cancel inline editor, or dismiss HUD and return focus to `Gemini.app` |

> **Why `⌃⌥F` instead of `⌥F`?** On macOS, `⌥F` is the native Cocoa text-editing binding for `moveWordForward:`. Binding `⌥F` hijacks cursor navigation while typing prompts in Gemini. `⌃⌥F` avoids the collision, and Settings warns you if you explicitly assign bare `⌥F`.

### Prefix Auto-Routing (`match_prefix`)

Give any folder a comma-separated list of prefixes or keywords (case-insensitive; ignores leading brackets like `[RFC]`, `【Notes】`, `#Swift`):

- `⚡ Architecture` → `OpenSpec, RFC, ADR, Swift`
- `🔍 Research` → `Paper, Bench, Eval`
- `🍵 Tea Notes` → `Yixing, Oolong, Tea`

Whenever you hit `⌃⌥F` on a matching chat, the target folder is pre-selected with **`Auto ↵`**—just press `Enter` and keep moving.

### Multi-Account Profiles & JSON Backup

- Switch profiles (`Default`, `Work`, `Personal`, ...) from either the Menu Bar or the top-right pill inside the HUD. Every profile has strictly isolated folders and bookmarks.
- Export or import your entire folder tree via **Settings → Local Backup & Privacy → Export / Import JSON Backup** for painless machine migration.

---

## FAQ

**Does deleting a folder or bookmark delete my conversation in `Gemini.app`?**
No. Deleting a folder promotes its child folders and chats upward in a single SQLite transaction. Removing a bookmark only removes the local reference in `folders.sqlite`; `Gemini.app` is never asked to delete anything.

**What happens when I use `Option+Space` Mini Chat?**
`GeminiFolders` detects that an auxiliary window—not the main chat window—has focus, pauses one-keystroke filing to prevent accidentally filing the background main window's conversation, and still lets you search and open any saved thread.

**What happens if I collapse Gemini's native sidebar?**
Filing pauses because the sidebar `AXOutline` is hidden, a one-click **Expand** button appears in the HUD, and clicking any saved conversation still opens it immediately via Deep Link.

**Will official `Gemini.app` updates break `GeminiFolders`?**
Because `GeminiFolders` never patches `Gemini.app`, updates install normally. If Google ever changes internal AX identifiers (`sidebar.conversation.*`), saved conversations remain safely stored in local SQLite and Deep Link opening continues working independently.

**Why a floating HUD instead of a permanently docked external sidebar?**
On multi-monitor setups where `Gemini.app` sits flush against a display edge, external docked panels have nowhere to attach cleanly and suffer from tracking jitter across Full-Screen Spaces and Stage Manager. A centered Sequoia HUD appears on the exact display hosting `Gemini.app` and stays out of your way until you summon it.

---

## License

[MIT](LICENSE) © 2026 elvis (`codebyelvis`)
