# Nook — AI Contributor Guide

> Entry point for all AI coding agents (Claude / Codex / Cursor / OpenCode / etc.). **Pointers and hard constraints only — no spec duplication.** Read this to know which docs are mandatory and which pitfalls to avoid.

## 1. What Nook Is

Nook turns the MacBook notch into a compact desktop control layer. Agent sessions (Claude / Codex / OpenCode / Cursor) + music + system status. See [README.md](README.md) for features and screenshots.

## 2. Required Reading (by priority)

### 2.1 Cross-project SwiftUI / macOS architecture lessons (mandatory before any UI change)

**[`docs/architecture/swiftui-macos-lessons.md`](docs/architecture/swiftui-macos-lessons.md)** — 7 lessons distilled from Nook's real bugs.

**Top 3 (must know before touching UI code)**:
1. **Never use layout measurement to derive self-size** (GeometryReader feedback loop = flicker)
2. **Buffer is a platform behavior problem, not a geometry problem** (macOS NSScroller gutter is direction-sensitive)
3. **Extract helpers beats writing comments** (single source of truth — cross-file magic numbers must become functions)

### 2.2 Project docs index

All specs / debug notes / architecture docs are indexed in [`docs/README.md`](docs/README.md), grouped by topic with a "when to read" column. Don't guess from filenames — check the index first.

Must-read before touching these modules (also present in the index; listing the high-frequency ones here):

| Module | Required reading |
|---|---|
| Any UI / SwiftUI | [`docs/architecture/swiftui-macos-lessons.md`](docs/architecture/swiftui-macos-lessons.md) |
| Picker (settings / agents / performance) | [`docs/specs/2026-07-07-picker-height-and-broadcast-pattern.md`](docs/specs/2026-07-07-picker-height-and-broadcast-pattern.md) |
| Panel height / scrollbar | [`docs/specs/2026-07-01-picker-panel-height-redesign.md`](docs/specs/2026-07-01-picker-panel-height-redesign.md) |
| ChatItem middle layer / new provider | [`docs/specs/2026-06-11-unified-chatitem-middle-layer-design.md`](docs/specs/2026-06-11-unified-chatitem-middle-layer-design.md) |
| opencode adapter / plugin | [`docs/specs/2026-06-17-opencode-v1.17-compatibility-matrix.md`](docs/specs/2026-06-17-opencode-v1.17-compatibility-matrix.md) (see §3.3 version caveat) |
| Session runtime / ingress / Claude reads | `docs/architecture/2026-10-22-*.md` |
| Peek (closed-state notification bar) | [`docs/specs/2026-12-01-peek-agent-live-status.md`](docs/specs/2026-12-01-peek-agent-live-status.md) |

### 2.3 Debug docs

Before reproducing a bug, check §3 of [`docs/README.md`](docs/README.md) for an existing root-cause note (reasoning flush, subagent impersonating a new session, opencode stuck on working, history loss after restart, etc.).

## 3. Hard Constraints (violating these regresses known bugs)

### 3.1 Picker Integration

When adding a picker, you **must**:
- Declare `PickerLayout` with compile-time `rowHeight` (must match the row's actual `verticalSublabel` flag)
- In `NotchMenuView` picker `onToggle`: **line 1** `markExplicitSet()` + **line 2** `viewModel.menuContentHeight = menuContentHeight`
- Same two lines in keyboard toggle handlers

You **must not**:
- Measure picker height with GeometryReader and write back to viewModel
- Adjust picker height anywhere outside the picker's `onToggle`
- Put picker state on viewModel without resetting it in the navigation API EXIT path

Full rules: [`docs/specs/2026-07-07-picker-height-and-broadcast-pattern.md`](docs/specs/2026-07-07-picker-height-and-broadcast-pattern.md) — "must do 3 + must not do 3".

### 3.2 Single Source of Truth (SOI)

Any **cross-file constant derived from data X** must be extracted as `func deriveFromX(_ x: X) -> CGFloat`. No inline magic numbers across files.

Example: header height = `settingsPageHeaderHeight(for: geometry)` (in `SettingsPageLayout.swift`). Do NOT inline `max(24, geometry.deviceNotchRect.height)` in `NotchViewModel` / `AgentSettingsView` / `NotchView` independently.

### 3.3 Cross-Process Event Compatibility

Before changing opencode adapter: read the v1.17 compatibility matrix. The PRIMARY vs DEFENSIVE detection paths have explicit design rationale (see `question.asked` dual-path) — do NOT casually merge them.

**Version caveat**: the matrix's detailed verification covers opencode v1.15.13 / v1.17.x. v1.18+ has a measured subset only (event frequencies from `/tmp/nook-debug.log` + the `session.idle` loss gap, 2026-10-23). Event names/payloads may still drift — re-run the spec's "复测方法" section before trusting it on newer versions.

**opencode 2.x is fully disconnected (measured 2.5.1, 2026-12-16)**: the plugin module contract changed (`default` must be `{ id, setup }`, not the v1 `server()` function), so `~/.config/opencode/plugins/nook` fails to load and Nook receives **zero** events. The whole event vocabulary was also renamed (`session.idle` → `session.execution.succeeded`, `message.part.*` → `session.text.*` / `session.tool.*`). See "opencode 2.x 实测" in the matrix before touching anything opencode-related.

**2.x session 生命周期陷阱**：不要用 `SessionPhase.ended` 表示「断连但保留会话」——`recheckAllSessions` 每 3 秒把 `.ended` 直接 `removeSession`，且它是终态、无法恢复。决策 B（保留会话行）必须用**新的断连态**：可逆 + TTL 回收 + 断连时清 `host`/`hostResolvedForPid`。新增 case 时注意对 `SessionPhase` 穷举 switch 的文件有 5 个（`SessionPhaseHelpers` / `StatusIcons` / `SessionListView` / `PeekStatusResolver` / `KeyboardTargetResolver`），全都没有 `default`，漏改即编译失败。详见 matrix §4.3 与 §4.4。

## 4. Progress Tracking (Critical)

Single PROGRESS.md in the project root. Not a per-commit ritual. Use the `/progressing` skill (source: `wuruofan/agent-skills`, installed at `~/.agents/skills/progressing` — replaces the old `progress-*` suite). Pick the right action by context:

- New session / returning to a project / "接着干 / 继续 / 之前干到哪了" / switched machine → `/progressing` (load)
- Mid-session, an entry's `Done when:` was just satisfied → `/progressing` (close)
- Session interrupted mid-way (network drop, switching machines, explicit handoff, pre-compaction) → `/progressing` (save) or `/progressing save`

### 4.1 Git merge / rebase / cherry-pick touching PROGRESS.md

Resolve by **union** (progressing skill, Save step 1): strip conflict markers, keep BOTH sides' entries (drop exact duplicate lines only — never choose between versions), stamp `> Last updated`, `git add PROGRESS.md`. Never pick one side at merge time; ambiguous near-duplicates surface at the next load's verify pass.

### 4.2 PROGRESS.md Is a Rolling Log

[PROGRESS.md](PROGRESS.md) is a recent-work log. PROGRESS holds 1-2 line pointers only — **architecture decisions and bug investigations must be persisted to `docs/specs/` / `docs/debug/` / `docs/architecture/` or code comments**, not just PROGRESS (detail is lost when entries age out).

### 4.3 Anti-patterns (workflow)

- ❌ Choosing one side of a PROGRESS.md conflict — union only (progressing Save step 1). Manual single-side resolution loses entries.
- ❌ Per-commit save ritual — routine commits with no unfinished work: do nothing.
- ❌ Missing closure suffix (`Done when:` / `Awaiting:` / `Restart:`) — invalid entry; no closure → `## Paused`.

## 5. Diagnostic Logging

`/tmp/nook-debug.log` (10 MB rolling) is enabled when the user toggles "Debug log" in settings. Enable it before reproducing a bug.

### 5.1 Debugging Rules (enforced)

1. **Read the log before claiming a bug.** Grep the FULL relevant window of `/tmp/nook-debug.log` first. (History: "Always+Confirm broken" claim was false — the flow worked, the log was never checked.)
2. **Never trigger the target app via `curl` to its local server.** The agent's own tools trigger the same paths: e.g. `Read` on `/etc/hosts` fires opencode's `permission.asked` → Nook notch expansion. Do not invent curl/abort/TUI-prompt workarounds — they are noisy, destructive, and waste user time.
3. **Trigger with the minimal native action** (Read a denied file, edit a file, etc.), then grep the log.

## 6. Build & Run

```bash
xcodebuild -project Nook.xcodeproj -scheme Nook -configuration Debug -destination 'platform=macOS' build
open ~/Library/Developer/Xcode/DerivedData/Nook-*/Build/Products/Debug/Nook.app
```

Tests: see README "Build From Source" + [docs/testing.md](docs/testing.md):

```bash
xcodebuild test -project Nook.xcodeproj -scheme Nook -configuration Debug -derivedDataPath build/TestDerivedData -destination 'platform=macOS'
```

---

**Reminder for AI agents**: This file is an entry pointer, not a knowledge base. **For specific decisions, read the linked spec / debug doc** — the summaries here are too short to be reliable.
