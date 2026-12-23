# Nook Docs Index

Read by task, not front to back. Hard constraints and commit rules live in [`../AGENTS.md`](../AGENTS.md); this file is navigation only.

## 0. Start Here

| Need | Doc |
|---|---|
| Before any UI / SwiftUI change | [`architecture/swiftui-macos-lessons.md`](architecture/swiftui-macos-lessons.md) — 7 lessons (mandatory) |
| Build & test | [`testing.md`](testing.md) |
| DMG packaging | [`packaging.md`](packaging.md) |
| Current work | [`../PROGRESS.md`](../PROGRESS.md) |

## 1. Architecture (cross-cutting)

| Doc | When to read |
|---|---|
| [`2026-10-22-architecture-governance.md`](architecture/2026-10-22-architecture-governance.md) | Changing app/session runtime ownership, session cleanup, or test-host bootstrap |
| [`2026-10-22-claude-read-lifecycle.md`](architecture/2026-10-22-claude-read-lifecycle.md) | Changing Claude file reads, cursor ownership, history sync, or in-flight result commits |
| [`2026-10-22-session-ingress-governance.md`](architecture/2026-10-22-session-ingress-governance.md) | Changing socket event ordering, provider registration, or pending chat-item budgets |

## 2. Specs (by topic)

### Agent / session pipeline

| Doc | When to read |
|---|---|
| [`2026-06-11-unified-chatitem-middle-layer-design.md`](specs/2026-06-11-unified-chatitem-middle-layer-design.md) | Changing the ChatItem middle layer / adding a provider |
| [`2026-06-11-opencode-clause-display-alignment-design.md`](specs/2026-06-11-opencode-clause-display-alignment-design.md) | Aligning OpenCode and Claude ChatItem rendering |
| [`2026-06-16-clause-chatitem-adapter-design.md`](specs/2026-06-16-clause-chatitem-adapter-design.md) | Claude ChatItem adapter internals |
| [`2026-06-16-claude-adapter-completeness-fix.md`](specs/2026-06-16-claude-adapter-completeness-fix.md) | AskUserQuestion / error-state adapter completeness |
| [`2026-09-29-session-list-reply-shortcut-target-design.md`](specs/2026-09-29-session-list-reply-shortcut-target-design.md) | Session list ⌃R single-pending jump |
| [`2026-12-15-agent-provider-layer-refactor.md`](specs/2026-12-15-agent-provider-layer-refactor.md) | **Before adding any new agent provider** — shared lifecycle machine, chat-item projector, liveness policy table |

### Picker & panel height

| Doc | When to read |
|---|---|
| [`2026-07-07-picker-height-and-broadcast-pattern.md`](specs/2026-07-07-picker-height-and-broadcast-pattern.md) | **Before adding/modifying any picker** (must do 3 / must not do 3) |
| [`2026-07-01-picker-panel-height-redesign.md`](specs/2026-07-01-picker-panel-height-redesign.md) | Panel height / scrollbar changes |

### opencode

| Doc | When to read |
|---|---|
| [`2026-06-17-opencode-v1.17-compatibility-matrix.md`](specs/2026-06-17-opencode-v1.17-compatibility-matrix.md) | opencode adapter / plugin changes (see AGENTS.md §3.3 version caveat) — **2.x 断链实测**见文末专节 |
| [`2026-07-10-opencode-permission-handling.md`](specs/2026-07-10-opencode-permission-handling.md) | permission.asked/replied flow, approval bar, auto-expand |
| [`2026-08-09-opencode-server-api-input.md`](specs/2026-08-09-opencode-server-api-input.md) | User-input path (server API vs tmux send-keys) |
| [`2026-08-13-opencode-multi-instance-pid-isolation.md`](specs/2026-08-13-opencode-multi-instance-pid-isolation.md) | Multi-instance pid/port/command-socket mapping |
| [`specs/fixtures/opencode-2x/README.md`](specs/fixtures/opencode-2x/README.md) | 2.x 事件词表的**原始落盘证据**（池 A / 池 B fixture + 探针模板 + 复核脚本）——matrix 里的每个数字都可在此复核 |

### Question & permission UI

| Doc | When to read |
|---|---|
| [`2026-09-02-question-tool-notch-prompt-design.md`](specs/2026-09-02-question-tool-notch-prompt-design.md) | Question panel / reply path / QuestionReplyProvider |
| [`2026-09-28-question-focus-select-and-key-hints-design.md`](specs/2026-09-28-question-focus-select-and-key-hints-design.md) | Single-select focus behavior / key hints |
| [`2026-12-09-agent-permission-reply-and-open-action.md`](specs/2026-12-09-agent-permission-reply-and-open-action.md) | Permission/question waiting states, inline-reply capability, unified Open action |

### Peek (closed-state notification bar)

| Doc | When to read |
|---|---|
| [`2026-12-01-peek-agent-live-status.md`](specs/2026-12-01-peek-agent-live-status.md) | Peek text, multi-agent rotation, lifecycle, completion notice |
| [`2026-12-02-peek-agent-live-status-plan.md`](specs/2026-12-02-peek-agent-live-status-plan.md) | Implementation record for that feature (historical) |

### Music glow

| Doc | When to read |
|---|---|
| [`2026-09-11-music-glow-transients.md`](specs/2026-09-11-music-glow-transients.md) | Glow transients / timeline |
| [`2026-09-14-music-glow-accent-refinement.md`](specs/2026-09-14-music-glow-accent-refinement.md) | Attack detection |
| [`2026-09-14-music-glow-adaptive-release.md`](specs/2026-09-14-music-glow-adaptive-release.md) | Sparse-passage release |

## 3. Debug Notes (already reproduced)

| Doc | Issue |
|---|---|
| [`2026-06-22-settings-page-scrollbar-flash.md`](debug/2026-06-22-settings-page-scrollbar-flash.md) | Settings scrollbar flash on picker expand/collapse |
| [`2026-06-23-bug-j-reasoning-flush.md`](debug/2026-06-23-bug-j-reasoning-flush.md) | Reasoning block at end of chat (intermittent) |
| [`2026-06-30-appearance-style-scrollbar-regression.md`](debug/2026-06-30-appearance-style-scrollbar-regression.md) | Appearance picker scrollbar flash regression |
| [`2026-07-23-subagent-cleanup-bug.md`](debug/2026-07-23-subagent-cleanup-bug.md) | Subagent child session surfacing as new top-level session |
| [`2026-09-15-codex-direct-history.md`](debug/2026-09-15-codex-direct-history.md) | Codex direct history recovery |
| [`2026-09-30-app-restart-chat-history-loss.md`](debug/2026-09-30-app-restart-chat-history-loss.md) | Chat history loss / event gap after app restart |
| [`2026-10-23-opencode-lost-idle-stuck-processing.md`](debug/2026-10-23-opencode-lost-idle-stuck-processing.md) | opencode finished but stuck showing working |
| [`2026-12-11-workbuddy-ask-not-hooked.md`](debug/2026-12-11-workbuddy-ask-not-hooked.md) | WorkBuddy AskUserQuestion never reaches Nook (client-side tool, no hook) |
| [`2026-12-15-minimax-missed-terminal-event-stuck-processing.md`](debug/2026-12-15-minimax-missed-terminal-event-stuck-processing.md) | MiniMax hit usage_limit and Nook showed working for ~12 min; quiet-expiry fallback now covers all hook-only providers |

## 4. Other

| Path | Contents |
|---|---|
| [`research/opencode-vs-claude-chat-item-processing.md`](research/opencode-vs-claude-chat-item-processing.md) | ChatItem processing differences between the two providers |
| `superpowers/` | Historical plans/specs archive; authoritative conclusions live in `specs/` and `architecture/` |
| [`../.agents/skills/nook-agent-hooks/SKILL.md`](../.agents/skills/nook-agent-hooks/SKILL.md) | Standard workflow for adding an agent hooks provider |
