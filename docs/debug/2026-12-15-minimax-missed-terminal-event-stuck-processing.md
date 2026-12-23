# Bug: MiniMax 用量耗尽后 Nook 长时间显示 working

> 日期: 2026-12-15 调查
> 状态: ✅ 已修复（2026-12-15，`SessionStore` 增加 hook-only provider 静默兜底）
> 受影响会话: `mvs_4a79ccf8664c459393c74d70d3d7a39f`（cwd `~/mine/rfw/agent-ex`）
> Owner: `SessionStore.recheckAllSessions()`
> 关联: [opencode 同类问题（漏掉终止事件）](2026-10-23-opencode-lost-idle-stuck-processing.md)
> 证据日志: `/tmp/nook-debug.log`（2026-12-15 01:36Z ~ 02:04Z 窗口）+ `~/.minimax/v2/observability/logs/**/runtime-*.log`

## 症状

MiniMax Code 侧会话已停（额度用尽），Nook 的会话列表/peek 仍显示进行中（`phase = .processing`），不会自行恢复。

## 结论（TL;DR）

**MiniMax 在 CLI 内部吞掉了这一轮的终止事件。**

`/tmp/nook-debug.log` 显示该 session 最后一条事件是 `01:51:30Z sessionStart`（MiniMax 的 `POST /resume`），
phase 因「已有 active 状态不重置」的规则保持 `processing`，此后**再无任何事件**（无 `Stop`、无 `processingStarted`）。

MiniMax 运行时日志同一时刻记录了失败原因：

```
[09:51:30.894] WARN llm_request_failed {..., "model":"DeepSeek-Flash", "response_status":429,
             "error":{"kind":"usage_limit","codes":["error","rate_limit_error"]}}
[09:51:32.457] INFO [quota-auto-resume] quota_auto_resume_timer_armed {..., "delay_ms":521664}
```

即 429 `usage_limit` 后 MiniMax 自己「挂起本轮、约 8.7 分钟后配额自动恢复」，期间不产生任何 hook。
用户看到 MiniMax 已停、Nook 仍在转圈，就是这个窗口。

**后续补充（同日 10:03Z）**：配额恢复后该轮真的继续跑完了，`02:03:35Z` 到达 `stop`。
所以这不是「永久卡死」，而是**终止事件被推迟了约 12 分钟**——期间的显示必须靠兜底，不能等 `Stop`。

## 根因

`recheckAllSessions()` 的静默兜底只覆盖 `.codex`（90s/600s）、`.opencode`（90s/600s，含等待审批）和
`.claude`（status 文件 idle）。hook-only provider（`.minimax` / `.trae` / `.workbuddy` /
`.antigravity` / `.cursor`）只有 `Stop` 一条结束信号，且只在工具边界发 hook：

- 正常一轮：`PreToolUse` / `PostToolUse` 之间有事件流，`Stop` 收尾；
- 请求失败、被 app 吞掉、用户退出 app：没有 `Stop`，也没有任何心跳 → 无事件可依赖。

排查时逐个核对了这 5 个 provider 的 hook 安装清单（`*HookInstaller.hookEvents`）：
都没有 SessionEnd 之外的第二结束信号，MiniMax 有 `SessionEnd`（已被 adapter 当作 `stop(status:"ended")`），
其余四个连 `SessionEnd` 都没有。

## 修复（已实施）

`recheckAllSessions()` 增加一个共享分支，覆盖 `quietExpiryHookProviders`
（`.antigravity` / `.trae` / `.workbuddy` / `.minimax` / `.cursor`）：

- 无运行中工具：静默 > 180s → `.idle`
- 有运行中工具（chat item `running`/`waitingForApproval` 或 `toolTracker.inProgress` 非空）：静默 > 1800s → `.idle`
  （工具在跑是活性正证据；hook-only provider 在 Pre/PostToolUse 之间**零事件**，用 opencode 的 600s
  会把 10 分钟以上的 build 误判成 idle 并把工具标 interrupted，随后 PostToolUse 到达还会留下假的
  interrupted 行。1800s 只作为最后兜底。）
- `.waitingForInput` / 审批提示**不自动过期**（用户的决策点）
- 过期时：`.idle`、清 `completionNotificationAt`（不响完成音）、停滞工具标 `.interrupted`、清 `toolTracker.inProgress`

阈值比 opencode 的 90s 宽：opencode 在生成期间持续发 `message.part.updated` 心跳，hook-only provider
纯文本生成期间**零事件**，90s 会误判。实测该 session 轮内最大静默 < 100s（工具密集），180s 留出余量。
Antigravity 有 `PreInvocation`/`PostInvocation` 心跳，180s 只会更保守。

写成一个 provider 集合而不是每个 provider 一份拷贝：这是同一类 bug，新增 hook-only provider 时
只需往集合里加一项（测试 `testQuietExpiryCoversEveryHookOnlyProvider` 会逐个覆盖）。

## 验证方法

1. 单元测试 `NookTests/SessionStoreHookOnlyQuietExpiryTests.swift`：5 个 hook-only provider 逐个过期、
   180s 边界、工具在跑的 1800s 窗口、等待态不过期。
2. 现场复现：MiniMax 跑到额度耗尽 → 约 180s 后 Nook 应变 `.idle`，日志出现
   `[minimax-lifecycle] activeQuietExpired session=... quietSeconds=... limitSeconds=180`。
3. 配额恢复后 MiniMax 继续跑工具时，`PreToolUse` 会重新把 phase 拉回 `.processing`；正常收尾的 `Stop` 仍会响完成音。

## 残留风险

1. 极长的纯文本生成（>180s 无工具）会被提前标 `.idle`，下一事件会拉回 `.processing`（一次闪烁，不丢会话）。
2. 配额等待期间显示 `.idle` 是「不长时间卡住」换来的有意取舍——这段时间 MiniMax 其实在排自动重试。
3. `.waitingForInput`（含 hook-only provider 的权限提示）仍无超时出口：用户直接在 app 里拒绝/中断时
   可能停在等待态，直到下一条 hook。这是已知遗留项，独立于本 bug。

## 相关代码位置

- `Nook/Services/State/SessionStore.swift`
  - `quietExpiryHookProviders` + `recheckAllSessions()` 中的共享 quiet-expiry 分支
    （阈值 `hookOnlyActiveQuietExpirationSeconds` / `hookOnlyRunningToolQuietExpirationSeconds`）
  - `shouldRemoveWhenProcessExits`：这些 provider 都不由 pid 退出回收
- `Nook/Services/Hooks/MiniMaxHookAdapter.swift` / `TraeHookAdapter.swift` / `WorkBuddyHookAdapter.swift` /
  `AntigravityHookAdapter.swift` / `CursorHookAdapter.swift`：`Stop` 是唯一（或近乎唯一）的结束信号
- `Nook/Services/State/MiniMaxSessionStateReducer.swift`：`sessionStart` 只在非 active 时重置 phase
