# Bug: WorkBuddy 的 AskUserQuestion 弹窗在 Nook 中无任何状态

> 日期: 2026-12-11 调查
> 状态: ✅ 已定论 —— **WorkBuddy 侧不产生 hook，Nook 无法通过 hook 集成感知**（非 Nook 可修复的缺陷）
> 受影响: WorkBuddy 5.12.3（底层 CLI `CodeBuddy Code`）的 `AskUserQuestion` 客户端交互
> Owner: `Nook/Services/Hooks/WorkBuddyHookInstaller.swift`（桥接脚本）+ `WorkBuddyHookAdapter`（事件分类）
> 关联: [agent permission reply / open action spec](../specs/2026-12-09-agent-permission-reply-and-open-action.md)（§Task 2 的 `Notification → question` 映射）
> 证据日志: `/tmp/nook-workbuddy-hook.log`（桥接侧临时诊断，2026-12-11 13:29–14:16）· `/tmp/nook-debug.log`

## 症状

WorkBuddy 会话里弹出 `AskUserQuestion` 提问弹窗后：

- Nook 会话列表没有任何 question 态，也不出现 question panel；
- 会话看起来只是 processing / idle；
- `/tmp/nook-debug.log` 里没有对应的 waiting / question 事件。

两个独立复现窗口（13:54 之前一次，14:15 之前一次），表现一致。

## 结论（TL;DR）

**WorkBuddy 的 `AskUserQuestion` 是客户端执行工具，不会触发 `PreToolUse` / `PermissionRequest` / `Notification` 任何 hook。**

因此 Nook 侧收不到事件不是丢包、不是解码失败、也不是 matcher 配置问题；在 WorkBuddy 提供新的 hook 事件之前，hook 集成无法覆盖这个场景。

## 证据

### 1. 桥接确实在工作（同窗口内其它事件全部到达）

临时在 `~/.workbuddy/hooks/nook-workbuddy-hook.py` 的 `main()` 里记录每次调用的 `argv` / `stdin` 长度 / 原始 payload 到 `/tmp/nook-workbuddy-hook.log`，统计截至 2026-12-11 14:15:51 共 **115 次调用**：

```
hook_event_name   count
PreToolUse          53   (Bash / Edit / Read)
PostToolUse         54   (Bash / Edit / Read)
Stop                 3
SessionStart         2
UserPromptSubmit     2
Notification         1
```

原始日志中 `AskUserQuestion` / `ask_user_question` / `askuser` 出现 **0 次**。同一时间 WorkBuddy transcript（`~/.workbuddy/projects/.../<session>.jsonl`）也只有 Bash/Edit/Read/Skill/Write/Grep 的 `function_call`，没有 ask 记录。

### 2. 唯一的 Notification 与 ask 无关

```json
{"hook_event_name":"Notification","notification_type":"auth_success",
 "message":"auth_success: 气球黑","title":"CodeBuddy Code",
 "permission_mode":"default","client":"WorkBuddy","version":"5.12.3"}
```

是登录成功通知。ask 没有产生同类事件。

### 3. WorkBuddy 实现层面：ask 走客户端 UI

`/Applications/WorkBuddy.app/Contents/Resources/app.asar` 中：

```js
this.host.appendPermissionPrompt?.(t, {
  title: `AskUserQuestion`,
  kind: `askuser_question`,
  rawInput: { questions: n }
}), this.host.markWaitingPermission()
```

且 `AskUserQuestion` 与其它客户端执行工具同组：

```js
Pg = [`Agent`, `TeamCreate`, `TeamDelete`, `SendMessage`, `ImageGen`, `AskUserQuestion`]
```

这类工具由 App 本地渲染并应答，不经过 harness 的 hook 分发点；这也解释了为什么 Bash/Edit/Read（harness 工具）的 `PreToolUse` 一直正常。

### 4. 会话状态文件同样没有等待语义

- `~/.workbuddy/sessions/<pid>.json`：只有 CLI host 心跳（pid / url / version），无 pending 交互；
- `~/.workbuddy/workbuddy.db` 的 `sessions.status`：当前为 `pending`，不区分“是否在等用户”，无法作为等待判定依据。

## 影响

- Nook 对 WorkBuddy 的 `AskUserQuestion` **无感知**：不显示 question panel、不提示等待、`⌃R` 也无目标。
- `WorkBuddyHookAdapter` 里 `Notification{notification_type: ask_user_question}` → question meta 的映射在当前 WorkBuddy 版本上是**死路径**（保留无害，其它 provider 可能复用同一类型）。
- 若 WorkBuddy 处于 `bypassPermissions`（本例），连 `PermissionRequest` 也不会出现，因此权限提示同样不会到达 Nook。

## 复测方法

1. 给桥接脚本加临时日志（**下次启动 Nook 会被安装器覆盖，属一次性诊断**）：

```python
    if raw.strip():
        # 在 `if raw.strip():` 之前插入
        with open("/tmp/nook-workbuddy-hook.log", "ab") as _log:
            _log.write(("--- len=%d argv=%r\n" % (len(raw), sys.argv[1:])).encode())
            _log.write(raw[:4096] + b"\n")
```

2. 在 WorkBuddy 里触发一次 `AskUserQuestion` 弹窗。
3. 检查 `grep -a -c "AskUserQuestion" /tmp/nook-workbuddy-hook.log`：
   - `0` → 复现本文结论（WorkBuddy 不发 hook）；
   - `>0` → WorkBuddy 版本已变更，按真实 payload 更新 `WorkBuddyHookAdapter`。

## 处置建议

1. **向 WorkBuddy 提需求**：ask 弹窗时发一个 hook（例如 `Notification{notification_type:"ask_user_question"}`），这是唯一干净、可持续的接入方式。
2. 不做私有状态探测（`workbuddy.db` / 本地 CLI host 端口）：无等待语义、随版本失效，且违反「不通过本地 server 触发目标应用」的调试约束。
3. 若确认放弃覆盖，应在 spec 的能力矩阵中显式标注 “WorkBuddy ask = 不支持”，避免重复排查。
