# GeminiFolders Architecture & Reverse-Engineering Notes

`GeminiFolders` is a standalone macOS 15+ companion app (`LSUIElement = true`) that adds multi-level folders, prefix auto-routing, and two-keystroke filing to Google's official native `Gemini.app` (`com.google.GeminiMacOS`) without patching the host binary, disabling SIP, or touching network traffic.

![Architecture Flow](assets/architecture-flow.svg)

## 1. Why Browser Extensions Cannot Work on macOS `Gemini.app`

Unlike Electron wrappers, `/Applications/Gemini.app` (`com.google.GeminiMacOS`) is a pure native **Swift + AppKit + SwiftUI + Metal + gRPC** macOS application compiled for `arm64` with Hardened Runtime enabled.

- Browser extensions (`Voyager`, `Ophel`, Userscripts) have no DOM or WebView to inject into.
- Patching or dylib-injecting the `.app` bundle breaks Google's code signature, Keychain entitlements, and silent auto-updates.

Therefore, `GeminiFolders` runs strictly as an **unprivileged, out-of-process macOS companion** interacting exclusively through official macOS Accessibility (`AXUIElement`) and native URL schemes (`googlegemini://`).

## 2. Verified Accessibility (`AXUIElement`) Contract

All structural assumptions below were empirically verified against live `Gemini.app` windows rather than guessed:

### Main Window Discovery (`AXMainWindow` vs `AXWindows`)
- When `Gemini.app` is inactive or in certain Space transitions, `kAXWindowsAttribute` may omit windows or include auxiliary windows (such as Preferences or `Option+Space` Mini Chat).
- `kAXMainWindowAttribute` reliably returns the main chat window (`AXRole = AXWindow`, `AXSubrole = AXStandardWindow`).
- To distinguish the primary chat window from Settings or Mini Chat windows, `GeminiAXClient` checks for the presence of `AXIdentifier == "sidebar_toggle"` (or `"omnichatOverviewButton"`). Crucially, `sidebar_toggle` remains present even when the user collapses the sidebar.

### Scoped Sidebar Traversal (Privacy & Latency)
```text
AXApplication (com.google.GeminiMacOS)
 └─ AXMainWindow (has sidebar_toggle)
     └─ AXGroup
         └─ AXSplitGroup
             ├─ AXGroup (Left Sidebar Pane — ONLY subtree traversed)
             │   └─ AXScrollArea
             │       └─ AXOutline
             │           └─ AXRow → AXCell → AXButton
             │               ├─ AXIdentifier = "sidebar.conversation.c_<16hex>"
             │               ├─ AXDescription = "<Conversation Title>"
             │               ├─ AXSelected = true | false
             │               └─ Actions = ["AXPress", "AXShowMenu"]
             ├─ AXSplitter
             └─ AXGroup (Chat Transcript Pane — NEVER traversed)
```

Three non-obvious UI quirks were discovered and handled explicitly:

1. **Title lives in `AXDescription`, not `AXTitle`**: Sidebar conversation buttons omit `AXTitle` completely. The clean conversation title is exposed in `AXDescription` (matching `AXAttributedDescription`), with zero child elements and no timestamp suffix.
2. **Active conversation detection**: `AXOutline.AXSelectedRows` is consistently empty (`0`). The active conversation must be determined by checking `AXSelected == true` on each sidebar `AXButton` and requiring an exact unique match (`count == 1`).
3. **`AXPress` return-code quirk (`-25200`)**: SwiftUI-bridged outline buttons frequently return `AXError.failure` (`-25200`) from `AXUIElementPerformAction(..., kAXPressAction)` even when the click succeeds and switches the thread in-place. `ConversationOpener` therefore verifies whether `AXSelected` transitioned to the target `chat_id` after a short settle window (`160 ms`) before deciding whether to invoke the Deep Link fallback.

## 3. Dual-ID Storage & Dual-Channel Opening

Native `Gemini.app`'s sidebar `AXOutline` virtualizes older threads—once a conversation scrolls out of the active viewport window, it no longer appears in the AX tree. Meanwhile, `Gemini.app`'s local SwiftData cache (`~/Library/Caches/com.google.GeminiMacOS/Gemini/user*/ChatInfo2.store`) stores two identifier columns in `ZCHATINFOSTOREDMODEL`:

- `ZCHATUUID` (`c_<16hex>`): 100% identical to the ID exposed by `AXIdentifier = "sidebar.conversation.<id>"`.
- `ZROBINCONVERSATIONID` (`c_<16hex>` or `NULL`): Usually equal to `ZCHATUUID`, but diverges on roughly 15% of threads and can be `NULL` on a small subset.

Empirical routing tests via `googlegemini://conversation/<id>` showed:
- `googlegemini://conversation/<ZCHATUUID>` switches threads **in-place** in the existing main window (without spawning extra windows) for both diverged dual-ID records, `NULL`-robin records, and off-screen historical threads.
- `googlegemini://conversation/<ZROBINCONVERSATIONID>` also works on many diverged threads and serves as a safe secondary fallback.

### Channel Selection Pipeline (`ConversationOpener`)

1. **Channel 1 — `AXPress` (Preferred for visible threads)**: Instant in-place switch inside the active sidebar outline, verified via `AXSelected`.
2. **Channel 2a — Deep Link via `chat_id`**: `googlegemini://conversation/<chat_id>` for off-screen historical threads, collapsed sidebars, or cold-launching `Gemini.app`.
3. **Channel 2b — Deep Link Fallback via `robin_id`**: If a distinct `robin_id` was captured and Channel 2a produced no window title or selection change, retry once with `googlegemini://conversation/<robin_id>`.

When filing a conversation, `RobinIDResolver` performs a single on-demand read-only point lookup using `SQLITE_OPEN_READONLY | SQLITE_OPEN_URI` with `?immutable=1` so `Gemini.app`'s live WAL is never locked or modified. It selects **only** `ZROBINCONVERSATIONID` by `ZCHATUUID`, never touches `ZENCRYPTEDPROTOBYTES`, and silently degrades to `nil` if the cache file is absent or schema changes.

## 4. Window-State & Mini Chat Safety Guards

| Detected State | Filing Current Chat | Browsing & Opening Saved Chats |
| --- | --- | --- |
| Main window focused, sidebar open, 1 selected chat | Enabled (`⌃⌥F → ↵`) | Enabled (Channel 1 + Channel 2) |
| `Option+Space` Mini Chat or Settings focused | **Paused** (prevents misfiling background main window thread) | Enabled (Deep Link / Main Window raise) |
| Main window focused, sidebar collapsed | **Paused** + one-click **Expand** button (`sidebar_toggle`) | Enabled (Channel 2 Deep Link) |
| Sidebar open, 0 selected chats (new blank chat / off-screen active thread) | **Paused** (no guessing) | Enabled |
| `Gemini.app` not running | Disabled | Enabled (Deep Link launches Gemini) |

## 5. Local Storage & Transactional Invariants

All user metadata lives in a single local SQLite database at `~/Library/Application Support/GeminiFolders/folders.sqlite` (`journal_mode = WAL`, zero third-party wrappers, direct C `libsqlite3`).

- **Profile Isolation**: `profiles`, `folders`, and `conversations` use composite primary keys prefixed by `profile_id` so multiple accounts (`Work`, `Personal`) stay cleanly separated.
- **Cycle Prevention (`BEGIN IMMEDIATE`)**: Moving folder `A` under `B` walks `B`'s ancestor chain atomically inside the write transaction and throws `FolderStoreError.cycleDetected` if `A` appears anywhere in the chain (also enforced during JSON backup import).
- **Non-Destructive Folder Deletion (`BEGIN IMMEDIATE`)**: Deleting folder `F` atomically promotes direct child folders (`parent_id = F.parent_id`) and conversations (`folder_id = F.parent_id`) in the same transaction before deleting `F`. Conversations are never silently purged, and `Gemini.app` remote chats are never touched.
- **No Auto-Purging History**: A conversation disappearing from the virtualized AX sidebar never triggers deletion. Only explicit open failures mark `unavailable_since`, leaving removal strictly to the user.

## 6. Deliberately Rejected Approaches

- **No CoreSpotlight indexing**: `mdfind` returns zero Gemini conversation records on macOS.
- **No background SQLite WAL / `FSEvents` daemon**: Unnecessary resource usage and complexity; on-demand capture when pressing `⌃⌥F` keeps background CPU at ~0%.
- **No docked magnetic sidebars in v0.1**: Multi-monitor layouts where `Gemini.app` hugs a left monitor bezel leave insufficient space for external docked panels, and Stage Manager / Full-Screen Spaces introduce chronic tracking jitter. A floating Sequoia HUD centered over `Gemini.app` avoids all of these failure modes.
- **No bare `⌥F` default shortcut**: `⌥F` is macOS's standard Cocoa `moveWordForward:` binding in text fields. Defaulting to `⌃⌥F` (mounted via Carbon `RegisterEventHotKey` only while `Gemini.app` is frontmost) avoids prompt-editing conflicts and requires zero Input Monitoring permission.
