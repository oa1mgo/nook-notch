---
name: nook-agent-hooks
description: "Use when adding a new desktop/CLI coding agent (Trae, WorkBuddy, CodeBuddy, Qwen Code, Cursor-likes, etc.) as a Nook SessionProvider driven by local hooks. Covers capability research, installer/config merging, bridge script, socket decoding order, ChatItem adapters, session reducer, UI checklist (icon, tint, settings rows, notch switches, ChatView open bar), and the tests/verification gate. Triggers: '接入 X 到 Nook', 'add provider X', 'X hooks', '新 agent 接入'."
---

# Nook Agent Hooks Integration

A repeatable procedure for wiring a third-party coding agent into Nook via **local command hooks** that forward JSON to the shared Unix socket `/tmp/nook.sock`.

Two completed exemplars to copy from:

- Trae: `Nook/Services/Hooks/Trae*.swift`, `Nook/Services/State/TraeSessionStateReducer.swift`, `NookTests/TraeAdapterTests.swift`
- WorkBuddy (Tencent CodeBuddy desktop): same file set with `WorkBuddy` prefix, `NookTests/WorkBuddyAdapterTests.swift`

If a new agent differs from both, diff against Trae first — it is the cleaner template.

## 0. Research gate (do not skip)

Never assume an app supports hooks. Prove it before writing code:

1. Look for a user-level config the app already reads:
   - Claude: `~/.claude/settings.json` (`hooks`)
   - Trae CN: `~/.trae-cn/hooks.json`; intl: `~/.trae/hooks.json`
   - WorkBuddy: `~/.workbuddy/settings.json` (`hooks`)
2. Confirm the schema from real data, not docs: read the existing file; if a user hook already exists, copy its exact shape.
3. If the config is empty, search the app bundle for hook event names:
   ```bash
   strings -a "/Applications/<App>.app/Contents/Resources/app.asar" \
     | grep -cE "SessionStart|PreToolUse|PostToolUse|UserPromptSubmit|hook_event_name"
   ```
   For Electron apps, extract `app.asar` and grep the harness JS for `hook_event_name`, `PreToolUse`, `hooks.json`.
4. Record which events exist and the payload field names. Anything not proven goes into the final report as an explicit assumption.

If the agent has **no** hook mechanism, stop and report — do not invent a log-tail workaround inside this flow.

## 1. Provider identity

- `SessionProvider`: add the case (place it after the most similar existing desktop provider), `displayName`, `systemImage` fallback, `defaultDirectoryName`, `needsHookPlaceholders: true`.
- `AgentPathsResolver`: add `<name>Directories` (only directories that exist), wire `isInstalled`, and the hooks-directory switch.
- `Settings`: add `<name>HooksEnabled` with default `true`; add the key to the defaults registration dictionary (a missing registration makes `bool(forKey:)` return `false`).
- `AppDelegate`: call `<Name>HookInstaller.installIfNeeded()` on launch, gated by the setting.
- `NotchViewModel.agentsItemCount`, `NotchActivityCoordinator`, `NotchView` switches, `PeekStatusResolver`, `SessionListView` — the compiler will point at every exhaustive switch; fix all of them.

**Install only runs at app launch.** After changing installer code you must fully quit and relaunch the app, otherwise stale hooks stay on disk (a plain `open` on a running instance does nothing).

## 2. Hook layer files (one-to-one with Trae)

| File | Responsibility |
|---|---|
| `<Name>HookModels.swift` | Envelope decode; `is<Name>Payload` must require `origin == "<name>"`; `resolvedToolUseId` hash fallback |
| `<Name>HookAdapter.swift` | Map hook events to provider-neutral session events; keyword heuristics for waiting states |
| `<Name>ChatItemAdapter.swift` | userPrompt / preToolUse / postToolUse / stop → `AdaptResult` |
| `<Name>HookInstaller.swift` | Bridge script + config merge (below) |
| `<Name>SessionStateReducer.swift` | sessionStart / processing / waitingForInput / stop; close dangling running tools |
| `NookTests/<Name>AdapterTests.swift` | decode + origin negative case + tool flow + stop + reducer + installer |

## 3. Bridge + installer rules (hard constraints)

- Bridge is a Python script written to `<config-dir>/hooks/nook-<name>-hook.py`, `chmod 755`.
- Bridge reads stdin JSON, injects `"origin": "<name>"`, sends one JSON line to `/tmp/nook.sock`, swallows `OSError`, and prints `{}` on stdout so the agent never blocks or overrides its own approval flow.
- Hook command must be `<detected python3 path> '<absolute bridge path>'`; quote with single quotes.
- Config merge must:
  - preserve every user entry (verify on a real profile, e.g. WorkBuddy's existing `sync-agents-skills.sh` SessionStart hook);
  - treat only entries whose `command` contains `nook-<name>-hook.py` as Nook-owned;
  - remove stale Nook entries before appending → idempotent reinstall;
  - write with `.prettyPrinted, .sortedKeys` and atomic replace;
  - never drop unknown top-level keys (`sandbox`, `enabledPlugins`, …).
- Matchers:
  - Claude-like schema without matcher = match all → preferred.
  - Trae requires a **regex**; `"*"` is invalid and silently drops the whole group. Use `".*"`.
- Back up the real config before the first real install (`cp ~/.workbuddy/settings.json /tmp/...backup.json`) and diff afterwards.

## 4. Socket decoding order

`HookSocketServer` decodes in a fixed order. Origin-tagged providers go **before** generic Claude/Cursor decoding; the generic decoder must stay last, because those payload shapes are identical.

```swift
if let trae = TraeHookEnvelope.decodeIfTrae(data) { ... }
if let wb = WorkBuddyHookEnvelope.decodeIfWorkBuddy(data) { ... }
// then Cursor / Antigravity / Claude generic
```

Never identify a provider by payload field shape when two agents share the Claude schema.

## 5. UI checklist

- Icon: prefer the official mark from `https://lobehub.com/icons/<name>`; the package `@lobehub/icons-static-svg/icons/<name>.svg` is fetchable directly. Convert to a SwiftUI `Canvas` path:
  ```bash
  npm i svgpath
  node -e "const p=require('svgpath');console.log(p(D).abs().unarc().unshort().round(3).toString())"
  ```
  then emit `p.move/addLine/addCurve/closeSubpath` at 24-unit scale (see `TraeLogoIcon`, `WorkBuddyLogoIcon`). Cut-outs (eyes) must use `FillStyle(eoFill: true)`.
- Colors: one source of truth — `SessionLoadingStyle.tint(for:)` in `ProcessingSpinner.swift`. Badges in `SessionListView` derive from it; never add a second hardcoded color table. Pick a hue that does not collide with existing providers (Claude orange, Codex blue, OpenCode near-white, Cursor gray, Antigravity purple, Trae green `#32F08C`, WorkBuddy teal `#0FB99B`).
- Settings page: main row + hooks status/toggle/refresh; update the keyboard-nav index math for every provider placed before it.
- ChatView: desktop agents get no composer. Show one "Open <App>" bar with `⌘O`, and call `viewModel.notchClose(restorePreviousApp: false)` only after `NSWorkspace.openApplication` succeeds, so focus stays on the opened app.
- ChatView scroll: hook providers enter ChatView with pre-populated `chatItems` (`alreadyLoaded = true`), so a count-based `scrollTo("bottom")` never fires. Pin to the visual bottom once in `.onAppear`.

## 6. Verification gate (all must pass)

```bash
xcodebuild -project Nook.xcodeproj -scheme Nook -configuration Debug -destination 'platform=macOS' build
xcodebuild test -project Nook.xcodeproj -scheme Nook -configuration Debug \
  -derivedDataPath build/TestDerivedData -destination 'platform=macOS'
```

Then real-machine checks:

1. Quit and relaunch Nook; confirm the agent's config now contains Nook entries **and** the user's original entries.
2. Confirm the bridge file exists and is executable.
3. Run one session in the agent; confirm the notch shows the session and tool rows.
4. Enable Debug log and grep `/tmp/nook-debug.log` for `[socket]` / the provider name.

## 7. Known traps

- Payload collision between Claude-compatible agents → `origin` tag, never shape sniffing.
- Trae matcher `"*"` is invalid regex → `".*"`; other schemas may omit matcher entirely.
- Sandboxed agents: Trae's default seatbelt profile already allows `/private/tmp` and does not deny network, so Unix-socket hooks work in "sandbox run" mode — **do not** tell users to switch to local auto-run. `network.allow` only accepts `tcp://` / `udp://`, so it cannot whitelist a UDS; no whitelist is needed.
- `PostToolUseFailure` → mapping it to `stop` may end the turn early if the agent keeps going. Verify on a real failure run; otherwise map to `processing`.
- Notification → waiting-state mapping is keyword-based (`approval/permission/confirm`); verify the agent's real `notification_type` values.
