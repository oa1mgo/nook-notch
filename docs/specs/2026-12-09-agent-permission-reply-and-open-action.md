# Agent 权限/问题应答与统一 Open 动作

> 状态：设计稿（v3，已并入 agent-ex 评审 P0/P1）
> 日期：2026-12-09
> 适用：SessionProvider 的 permission / question 等待态、SessionListView 行内动作、ChatView、QuestionPanelView、⌃R

## 1. 问题

Nook 把「agent 在等用户」统一映射成 `waitingForInput` / `waitingForApproval`，但不同 agent 的**回执通道**完全不同：

- 能通过已接通的 hook/socket 把 allow/deny 或答案回给 agent（Claude、OpenCode）；
- 只能显示，必须把用户送回 agent 自己处理（Trae / WorkBuddy / MiniMax / Codex / Antigravity）；
- 同一个 agent 还可能同时存在 CLI（tty/tmux）和桌面 App 两种宿主。

现状导致四类问题：

1. **事件没订阅**：WorkBuddy 的删除确认走 `PermissionRequest`，安装器之前没装，Nook 完全没反应。
2. **事件被丢弃**：Trae 的提问是 `Notification(notification_type=ask_user_question)`，适配器白名单不匹配，静默丢弃。
3. **有事件但路由是死路**：桌面 agent 进入等待态后，点行内按钮/⌃R 会打开 QuestionPanel 的 `Go to Terminal` 卡片；桌面 App 没有 tty/pid，`tryFocusTerminal` 直接失败。
4. **能力判断没有唯一事实源**：`SessionMonitor` 按 `opencodeRequestId` 分通道，`SessionListView` 按 phase 分通道，`QuestionPanelView` 又按 provider 级 `supportsInlineAnswer` 分通道，三处各判各的。

## 2. 证据（2026-12-09 实机）

**Trae（事件被丢弃）**

```
08:17  waitingForInput            ← permission_prompt（含 "permission"）命中
08:49  仅 processingStarted       ← ask_user_question 未命中白名单，被丢弃
```

该次 payload：

```json
{"hook_event_name":"Notification","notification_type":"ask_user_question",
 "message":"Agent is waiting for your answer"}
```

**WorkBuddy（事件没订阅）**

- WorkBuddy 日志：`[TaskNotify] pending: session=35ce072b… kind=permission`（01:09:59）。
- Nook 同一会话最后事件停在 01:09:04，之后无任何 hook 事件。
- `~/.workbuddy/settings.json` 的 hooks 键当时没有 `PermissionRequest`。

**MiniMax（检测成功，但路由死路）**

```
01:48:46  [socket] Received MiniMax passthrough: waitingForInput(...)
01:48:46  [minimax-lifecycle] waitingForInput
01:48:46  [notch-notification] soundPlayed provider=minimax
01:48:57  [focus] session.pid is nil, cannot focus terminal
01:48:57  [question] focusTerminal failed        ← 连点 4 次
01:49:08  processingStarted                      ← 用户在 MiniMax 内点允许
```

MiniMax runtime 日志同一时刻：`09:49:08 POST /minimax-desktop/api/v1/permission/batch-reply`。

## 3. Agent 回执能力矩阵（已核实）

| Agent | Permission 事件 | 契约能否回 allow/deny | 当前 Nook 能力 |
|---|---|---|---|
| Claude Code | `PermissionRequest`（阻塞） | ✅ `hookSpecificOutput.permissionDecision` | ✅ 内联审批（查 pending 表） |
| OpenCode | `permission.asked` | ✅ `permission.reply`（含 Always） | ✅ 内联审批（信 `opencodeRequestId`） |
| Codex | `PermissionRequest` | ✅ 二进制含 `permissionDecision` | ❌ 桥接未阻塞回读；且行内按钮只认 `.waitingForApproval`，`waitingForTerminalApproval` 目前**没有**内联按钮 |
| MiniMax Code | `PermissionRequest` | ✅ 契约支持 decision | ❌ external-only：hook timeout 5s / socket 2s（`MiniMaxHookInstaller`），来不及人工点击 |
| Trae | `Notification(ask_user_question)`；`PreToolUse` | ⚠️ 提问无回执；桥接当前固定输出 `{}`，未接 PreToolUse decision | ❌ external-only |
| WorkBuddy | `PermissionRequest` | ❌ 未发现 decision 输出契约；桥接固定 `{}` | ❌ external-only |
| Antigravity | 内置权限提示 | ❌ 桥接固定 `{}` | ❌ external-only |

> 能力判断以「**该会话当前是否有已接通的回执通道**」为准，不按 provider 名字，也不按「有没有 ID」。

## 4. 根因归纳

| # | 根因 | 影响 | 状态 |
|---|---|---|---|
| R1 | 安装器漏装 `PermissionRequest`（WorkBuddy） | 事件收不到 | 已修 |
| R2 | Notification 类型白名单过窄（Trae `ask_user_question`） | 事件被静默丢弃 | 已修 |
| R3 | 能力判断散落三处（SessionMonitor / SessionListView / QuestionPanelView），无唯一事实源 | 判定不一致 | 待修 |
| R4 | 降级动作写死「Go to Terminal」，没有桌面 App 分支 | 死路 | 待修 |
| R5 | ⌃R / 行点击无条件进 QuestionPanel，且 permission 与 question 混用 | 空面板 / 走错路径 | 待修 |
| R6 | 宿主信息没有明确的数据持有者，行内入口仍只认 `desktopAppName`，`ps` 探测留在 body 附近 | 按钮消失 / 主线程卡顿 | 待修 |
| R7 | Open 启动失败静默 return，无日志/反馈；终端兜底未复用 `TerminalFocusHelper` | 第二个死路 | 待修 |

## 5. 设计

### 5.1 三个事实源，各归其位

不要把「状态」「提示内容」「连接」混成一个 stored 结构。拆成三层：

| 层 | 内容 | 持有者 | 生命周期 |
|---|---|---|---|
| `phase` | 会话状态（waiting/processing/…） | `SessionState` | 现有逻辑，**唯一状态源** |
| `PromptMeta` | `kind`（permission/question）、`toolName`、`summary` | `SessionState`（会话级临时元数据） | 进入 waiting 时写入，离开 waiting 时清空 |
| `AnswerRoute` | 能否回执（socket / requestId） | **连接层**（`HookSocketServer` / OpenCode 客户端） | 请求建立时存在；回复、写失败、Stop/PostToolUse、socket 断开或契约超时时消失 |

**清理点只保留一个**：`phase` 的 `didSet`。

```swift
// SessionState
var phase: SessionPhase {
    didSet {
        if !phase.isWaiting { promptMeta = nil }
    }
}
var promptMeta: PromptMeta?   // kind / toolName / summary

mutating func enterWaiting(_ target: SessionPhase, meta: PromptMeta?) -> Bool {
    guard target.isWaiting, phase.canTransition(to: target) else { return false }
    phase = target
    promptMeta = meta
    return true
}
```

- 不新增与 `phase` 并行的 stored 能力字段；
- 普通 `phase` 赋值不需要逐处修改；所有「进入 waiting」的 ingress 必须统一调用 `enterWaiting`，不要分散地先写 `phase` 再写 `promptMeta`；
- `meta == nil` 表示显式的 kindless waiting（普通 turn 完成、权限拒绝后的 waiting 等），同时用于清掉 waiting→waiting 迁移时遗留的旧 meta；
- 任何离开 waiting 的路径（processing / stop / idle）都会自动清空，不会出现幽灵按钮。
- 任何完整重建 `SessionState(...)` 的路径都必须携带现有 `promptMeta`、`host`、`hostResolvedForPid`；不可依赖默认值。cwd 修复、provider reducer 重解析和会话复制都属于这一类。
- `enterWaiting` 仍受 `SessionPhase.canTransition` 约束。Task 1 必须补显式迁移：`idle → waitingForInput`、`waitingForInput → waitingForApproval`、`waitingForInput → waitingForTerminalApproval`；否则 Stop 落到 idle 后再来 question/permission 会被静默拒绝。

`promptMeta.kind` 必须由 ingress 显式给出，**不能从 phase 推断**，因为 WorkBuddy/MiniMax 的 permission 也映射到 `waitingForInput`，与 question 同 phase。

### 5.2 回执通道（AnswerRoute）按通道判定

`canReply` 是一个通过协议注入的**函数**，不是 stored 字段。生产实现读取连接层，测试注入 fake：

```swift
enum PromptKind: Equatable, Sendable { case permission, question }

struct PromptMeta: Equatable, Sendable {
    let kind: PromptKind
    let toolName: String?
    let summary: String?
}

@MainActor
protocol PromptCapabilityResolving {
    func canReply(to prompt: PromptMeta, session: SessionState) -> Bool
}

struct LivePromptCapabilityResolver: PromptCapabilityResolving {
    func canReply(to prompt: PromptMeta, session: SessionState) -> Bool {
        switch (prompt.kind, session.provider) {
        case (.permission, .claude):
            guard let toolUseId = session.pendingToolId else { return false }
            return HookSocketServer.shared.hasPendingPermission(toolUseId: toolUseId)
        case (.permission, .opencode):
            return session.activePermission?.opencodeRequestId != nil
        case (.question, .opencode):
            return session.pendingQuestionContext?.requestId != nil
        default:
            return false
        }
    }
}
```

- **Claude**：`HookSocketServer.pendingPermissions` 以 `toolUseId` 为 key（`HookSocketServer.swift#L705`）。补两件事：
  1. 新增 `hasPendingPermission(toolUseId:)`，capability 判定必须按当前 `pendingToolId` 精确匹配；现有 `hasPendingPermission(sessionId:)` 保留给概览用途，不能用于显示按钮；
  2. 新增 `onAnswerRouteChanged(sessionId:toolUseId:available:)` 连接层回调。pending 新增、回复、写失败、`Stop`/`PostToolUse` 清理时必须发送，`SessionRuntime` 转成 SessionStore 事件后调用 `publishState()`，保证 UI 重新评估 `canReply`，而不是停留在最后一次快照。
- **不做年龄 TTL 猜测**：审批可能等待人类任意时长。默认只在明确失效点清理；若未来接入 provider 契约超时，必须与真实 hook timeout 对齐，并通过同一个 `onAnswerRouteChanged` 通知 UI。禁止只从 pending 表静默删除。
- **回调枚举必须完整**：清空全部 pending、`cleanupSpecificPermission`、`cleanupPendingPermissions`、toolUseId 回复路径、bySession 回复路径、encode/write failure 都要走同一回调；toolUseId 路径当前只有日志，必须补 failure 通知。回调在 `permissionsLock` 外执行，并沿 `SessionRuntime.onPermissionFailure → ingress → SessionStore.publish` 的既有异步模式。
- **OpenCode**：没有 pending 表，回复本身就是 fire-and-forget。能力判断就是「字段非 nil」，回复成功后字段被清即自动降级。**不假装有 pending 表。**
- Claude 的 `AskUserQuestion` 属于 `waitingForInput`，当前走「去终端」，仍按 `.externalOnly` 处理（不引入新的内联通道）。

### 5.3 AskUserQuestion 型 waiting 必须绑定 kind

评审 P0：现有多个入口直接产出无载荷的 `waitingForInput`，如果不补绑定，按 §5.4 的判定树会让**提问行没有任何入口**（比现状还差）。

必须补绑定的入口：

| 入口 | 绑定 |
|---|---|
| Claude `PermissionRequest`（非 AskUserQuestion） | `.permission` + `toolName` |
| Claude `PermissionRequest` 但 tool 为 AskUserQuestion | `.question` + `toolName` |
| Claude `PreToolUse(AskUserQuestion)` | `.question` + `toolName` |
| OpenCode `permission.asked` | `.permission` |
| OpenCode `question.asked` | `.question` |
| Codex `waitingForTerminalApproval` | `.permission` + `toolName` |
| Trae `Notification(ask_user_question)` | `.question` |
| Trae `Notification(permission / approval / confirm)` | `.permission` + `toolName`（若 payload 提供） |
| WorkBuddy `PermissionRequest` | `.permission` + `toolName` |
| MiniMax `PermissionRequest` | `.permission` + `toolName` |
| Antigravity `PreToolUse(AskUserQuestion)` | `.question` + `toolName` |

落点不止 adapter：`*HookModels` → adapter → `SessionEvent` → `SessionRuntime` → `*SessionStateReducer` / `SessionStore` 全链路都要能携带 `PromptKind` / `toolName`。`SessionEventIngress` 只是队列，不携带业务载荷，不能把改动只写在这里。

只为当前 adapter 真实存在的入口绑定 kind。Trae 当前没有 `PermissionRequest`，Antigravity 当前没有 `PermissionRequest`；不要为了表格自洽新造不可达分支。

必须补 kind 的现有同 phase 迁移：

- Claude 权限拒绝后的 `waitingForApproval → waitingForInput` 必须传 `nil` 或真实 question meta，不能伪造 `.permission`；
- SessionStore 的 5 处 “next pending tool” 迁移必须同步更新 `promptMeta.toolName`，并保持 kind 为 `.permission`；
- Trae/WorkBuddy 的 Notification / PreToolUse 入口必须按具体通知类型或 tool name 拆分 question/permission，不能沿用单个 boolean 混合分类。

### 5.4 UI 规则

行内右侧动作（等待态）：

```
promptMeta == nil
└─ 普通 waiting：不显示 question Reply，不显示任务 Open，⌃R 无动作

promptMeta.kind == .permission
├─ canReplyPermission → Approve/Reject(/Always)
└─ !canReplyPermission + destination != nil → 单个 Open 图标

promptMeta.kind == .question
├─ canReplyQuestion → 单个 Reply 图标
└─ !canReplyQuestion + destination != nil → 单个 Open 图标
```

- `showsInlineApprovalButtons` 改为：`phase.isWaitingForApproval && canReplyPermission`，并保留 `askUserQuestion` 的排除。**注意**：Codex 目前不在 `isWaitingForApproval`，不会出现「假按钮」；本条是为将来接 Codex 内联时防止误显示。
- `⌃R`：
  - `canReplyQuestion == true` → 进问题面板；
  - 只有 permission → **无动作**；
  - `externalOnly` → 执行 Open；
  - `promptMeta == nil` 的普通 waiting → **无动作**；
  - trigger 的唯一 owner 上移到 `NotchView` 根视图：直接解析 `sessionMonitor.instances`，question 路径执行 `notchOpen + pushTo(.question)`；externalOnly 直接执行 Open。这样 menu/settings/chat/instances 各 opened 页面共用一套路由；
  - 当前 ShortcutManager 只有 local monitor，notch 关闭时其他 App 的 ⌃R 不会进入 Nook。本 spec 不新增全局 ⌃R 热键，也不把 closed-state 可用写成验收项；
  - `SessionListView` / `ChatView` 不再各自持有 `$keyboardReplyTrigger` 消费逻辑，避免 opened/closed 分裂和双消费；
  - target 选择（0/1/2+、highlight）抽成纯函数，`NotchView` 只执行结果。
- `SessionListView` 的 Reply 图标与 `⌃R` target set 都只包含 `promptMeta.kind == .question && canReplyQuestion == true` 的会话，不能继续用 `phase == .waitingForInput` 代表“有问题”。
- 等待态行内 Open 按钮显示条件 = `promptMeta != nil && destination(for:) != nil`，不再看 `provider.desktopAppName`。
- 行内 if 链必须按 `approve/reply → Open → archive` 重排。Open 不能继续放在最前；否则 Claude 终端 permission 的 Approve/Reject 会被 Open 顶掉。
- ChatView 的 composer 替换规则独立保留：Codex/OpenCode 仍只在 `!canSendMessages && session.host == .desktop(bundle)` 时显示 Open 条；不能把行内 `destination(for:) != nil` 全量套到 ChatView，否则 Claude 终端会话也会被吞掉 composer。
- ChatView 对 plain waiting 的既有 `Go to Terminal` 提示可以保留，但不算本 spec 的 question Reply 或任务 Open；新判定只移除伪 question/任务入口。
- QuestionPanel：降级卡片按 `destination` 渲染 `Open <App>` / `Go to Terminal`，动作统一走 `SessionOpener`，删除 `as? TerminalFallbackProvider`。

UI 决策必须抽成可单测的纯函数 / 纯属性，例如：

```swift
enum PromptAction { case approvePermission, replyQuestion, open, none }
@MainActor
func promptAction(for session: SessionState, resolver: PromptCapabilityResolving) -> PromptAction
```

SessionListView、ChatView、QuestionPanelView 只执行该决策，不再各自复制 `phase + provider + pending` 判断。
`SessionState.showsInlineApprovalButtons` 不能继续做无依赖 computed property；改为 `showsInlineApprovalButtons(using resolver)`，或由 `SessionMonitor` 提供已解析结果。

### 5.4.1 ChatView 的显示态提示

现状：`externalAgentOpenTarget` 在底部栏优先级最高，permission/question 不是 chatItem，所以只显示 `Open <App>`，不说明在等什么。

改为在 Open 条上方加 `needsActionBanner`：

| prompt | 文案 |
|---|---|
| permission + toolName | `Waiting for approval: <toolName>` |
| permission 无 toolName | `Waiting for approval` |
| question | `Waiting for your answer` |
| 无 promptMeta | 仅 `Open <App>`（保持现状） |

- 复用同一个 `SessionOpener`，不新增第二个动作；
- 不写入 `chatItems`，避免污染历史。

### 5.5 宿主：由 `SessionStore` 预计算，UI 只读

```swift
enum SessionHost: Equatable, Sendable {
    case terminal
    case desktop(bundleURL: URL?)
    case unknown
}
```

- `SessionState` 存 `host` + `hostResolvedForPid`；
- `SessionStore` 在 **pid 赋值/变化**（`enrich*` 已在补 pid）、**会话重载**、**会话移除** 三个事件重算/清空；
- `hostResolvedForPid: Int?` 记录当前 host 对应 pid；异步探测使用 `Task.detached` 或等价的 non-main executor，完成后回到 SessionStore actor 写入，并丢弃 pid 已变化的过期结果。禁止把 `ProcessTreeBuilder.buildTree()` 搬回主线程；
- `destination(for:)` **纯读** `host`，不在 body 里跑 `ps`；
- 探测逻辑从 ChatView 私有迁出为共享 `DesktopHostDetector`，needles 覆盖 trae / workbuddy / minimax / codex / opencode / cursor / antigravity；
- Antigravity 当前 hook lifecycle 只携带 `sessionId + cwd`，没有 pid。实现前必须二选一补齐宿主证据：把 bridge 可提供的 pid 透传到 `AntigravitySessionEvent` 与 reducer，或为该桌面 App 配置已验证的 bundle identifier/name fallback。Cursor 当前没有 waiting 入口，不纳入本动作矩阵。没有证据时不得声称已通过进程祖先识别。
- `provider.desktopAppName` 只在 `host == .unknown` 时兜底；
- 规则顺序：
  1. `host == .terminal` → `.terminal`
  2. `host == .desktop(bundle)` → `.app(bundle)`
  3. `isInTmux || tty != nil` → `.terminal`
  4. `host == .unknown && provider.desktopAppName != nil` → `.app(byName)`
  5. `pid != nil` → `.terminal`
  6. 否则 `nil`（不显示 Open）
- 注意：桌面 agent 也有 pid，**pid 存在不等于终端**；`host == .desktop` 优先。

### 5.6 统一 Open 动作与失败行为

```swift
enum SessionOpenDestination {
    case terminal(session: SessionState)
    case app(ExternalAgentOpenTarget)
}

struct ExternalAgentOpenTarget {
    let appName: String
    let bundleURL: URL?
    let bundleIdentifier: String?
}

@MainActor
struct SessionOpener {
    let appLauncher: AppLaunching
    let terminalFocuser: TerminalFocusing

    func destination(for session: SessionState) -> SessionOpenDestination?  // 纯读
    func open(_ destination: SessionOpenDestination) async -> Bool
}
```

- 依赖注入：`AppLaunching`（lookup / activate）、`TerminalFocusing`（focus）两个协议，默认实现用 `NSWorkspace` / `TerminalFocusHelper`，测试注入 fake。否则 §8 的失败用例写不出来。
- `.terminal` 必须复用 `TerminalFocusHelper`（tmux → 进程树 → 终端 bundle 三级兜底），不硬编码 `open -a Terminal`。
- `.app` 名称解析顺序：精确 `bundleURL` → `/Applications` / `~/Applications` 名称匹配 → `bundleIdentifier` 的 `NSWorkspace.urlForApplication(withBundleIdentifier:)` → 失败。没有 bundle id 的 provider 只能走名称匹配，不能声称有 LaunchServices 兜底。
- 失败行为按入口分别规定：
  - QuestionPanel：`errorMessage`；
  - ChatView：`needsActionBanner` 显示错误；
  - SessionListView：写日志 + 保持 notch 打开（行内不放错误文案）；
  - `trae://` 这类 URL scheme 兜底没有回调，视为「已尝试、结果未知」，记日志但**不关闭** notch。

### 5.7 代码落点

| 文件 | 改动 |
|---|---|
| `Nook/Models/SessionState.swift` | `phase.didSet` 清 `promptMeta`；新增 `promptMeta`、`host`、`hostResolvedForPid`、`enterWaiting(_, meta: PromptMeta?)`；init 增加新字段参数 |
| `Nook/Models/SessionPhase.swift` | 不改既有 helper；新增 `isWaiting` 聚合（若没有） |
| `Nook/Models/SessionEvent.swift` | event 携带 `PromptKind` / `toolName`；新增回执路由失效事件；`determinePhase` 的 AskUserQuestion 特例与 promptMeta 分类共用同一 tool classifier |
| `Nook/Services/Session/SessionRuntime.swift` | provider event 转成统一的 prompt meta；回执失效事件入 ingress |
| `Nook/Services/Session/SessionEventIngress.swift` | 队列支持回执路由失效事件；不承载 prompt 业务分类 |
| `Nook/Services/Hooks/*HookModels.swift` | 保留/补齐 toolName、notificationType 与可用的 pid 字段 |
| `Nook/Services/State/SessionStore.swift` | 各 waiting ingress 调用 `enterWaiting`；5 处 next-pending 更新 meta；pid 变化时重算 `host`；会话移除清空；所有完整重建保留新字段与 `pendingQuestionContext` |
| `Nook/Services/State/*SessionStateReducer.swift` | `waitingForInput` 带 `PromptKind` / `toolName` |
| `Nook/Services/Hooks/HookSocketServer.swift` | 按 toolUseId 精确查询；新增 `onAnswerRouteChanged`；所有明确清理/失败点通知；只在明确失效点清理 |
| `Nook/Services/Session/SessionMonitor.swift` | 注入 `PromptCapabilityResolving`；能力判定统一走 resolver；**发送仍按 `activePermission.opencodeRequestId` 分流**；点击时再次检查 route，失效则降级 Open |
| 新增 `DesktopHostDetector`（可从 ChatView 抽出） | 共享 needles；由 SessionStore 持有并通过构造参数注入 fake |
| 新增 `SessionOpener` / `AppLaunching` / `TerminalFocusing` | 统一宿主解析与执行；依赖注入 |
| `Nook/UI/Components/ExternalAgentLauncher.swift` | 返回 `Bool`；补 bundle identifier / LaunchServices 兜底与失败日志；改为实现 `AppLaunching` |
| `Nook/UI/Views/SessionListView.swift` | 行内重排 approve/reply → Open → archive；移除本地 `⌃R` 消费；`showsInlineApprovalButtons(using:)` |
| `Nook/UI/Views/ChatView.swift` | 删除私有宿主探测，改用 `session.host`；保留 composer 替换条件；补 `needsActionBanner`；移除本地 `⌃R` 消费 |
| `Nook/UI/Views/QuestionPanelView.swift` | 降级卡片改用 `SessionOpener`；删除 `as? TerminalFallbackProvider`；无 inline provider 时走 destination fallback |
| `Nook/UI/Views/NotchView.swift` | 成为 `⌃R` 唯一常驻 owner；compact chip、点击、自动展开统一走 question-entry helper（含 `requestId != nil`） |
| `Nook/UI/Components/CompactQuestionActivityView.swift` | 改用同一 question-entry helper，避免第四处 gate 漏改 |
| `Nook/App/AppDelegate.swift` | QuestionReplyProvider 注册表只保留真实 inline provider（当前 OpenCode） |
| `Nook/Services/Question/*` | 删除 TerminalFallbackProvider 注册与重复 terminal-only 分支；fallback 统一走 SessionOpener |
| `Nook/Services/Hooks/WorkBuddyHookInstaller.swift` | 已加 `PermissionRequest` |
| `Nook/Services/Hooks/WorkBuddyHookAdapter.swift` / `MiniMaxHookAdapter.swift` | 已映射 permission；补 `toolName`；Notification/PreToolUse 按类型拆 kind |
| `Nook/Services/Hooks/TraeHookAdapter.swift` | 已加 `ask_user_question`；拆分 question 与 permission/approval |
| `Nook/Services/Hooks/AntigravityHookAdapter.swift` | 只给现有 `PreToolUse(AskUserQuestion)` 补 `.question`；不新增不存在的 `permissionrequest` |

## 6. 不做 / 暂缓 / 未决

- **不做**：为 WorkBuddy / Antigravity 实现内联审批（无决策回执）。
- **暂缓**：Codex 阻塞桥接。二进制具备 `permissionDecision`，但需先确认 timeout 与 fail-open/fail-closed；在此之前一律 external-only。
- **暂缓**：MiniMax 内联审批（hook timeout 5s / socket 2s）。
- **不做**：Trae `ask_user_question` 回执。
- **接受行为变更**：Claude / Trae 等 external-only question 的 `⌃R` 从“进入面板再点 Go to Terminal”改为直接执行 Open；行内只显示一个 Open。QuestionPanel 降级卡仅作为历史态/异常态兜底。
- **目标行为**：notch opened 时，⌃R 在 menu/settings/chat/instances 各页面统一走同一个 owner；本 spec 不新增 notch closed 的全局 ⌃R。
- **未决**：多窗口/多实例时 `NSWorkspace.activate` 只能到 App 级。
- **未决**：OpenCode `question.asked` 的 `requestId` 可能为 nil（合并路径），此时 `canReply` 为 false，按 external-only 处理；`NotchView` 自动展开需同步 gate。
- **落地前核对**：Antigravity 的固定 desktop bundle identifier 或 bridge pid 字段必须实机确认；不接受只写猜测 needles 后声称宿主识别完成。

## 7. 验证

自动化：

```bash
xcodebuild test -project Nook.xcodeproj -scheme Nook -configuration Debug \
  -derivedDataPath build/TestDerivedData -destination 'platform=macOS'
```

必须新增/保留：

- Trae：`ask_user_question` → `waitingForInput` + `.question`；`idle_prompt` → 忽略。
- WorkBuddy：`PermissionRequest` → `waitingForInput` + `.permission` + toolName；用户原有 hook 不被覆盖。
- **清理唯一入口**：`phase` 从 waiting 切到 processing/stop 后 `promptMeta == nil`；不依赖任何一处手工清理。
- **状态机补齐**：`idle → waitingForInput`、`waitingForInput → waitingForApproval`、`waitingForInput → waitingForTerminalApproval` 均允许；Trae/WorkBuddy 先 Stop→idle 再收到 question/permission 时仍能进入 waiting。
- **能力判定**：
  - Claude pending 存在 → `canReply == true`；pending 被 Stop/PostToolUse/明确断连清掉 → `false`；
  - Codex `waitingForTerminalApproval` → `canReply == false`；
  - OpenCode `requestId == nil` → `canReply == false`。
- **Claude AskUserQuestion 分类**：`PermissionRequest + AskUserQuestion` 与 `PreToolUse(AskUserQuestion)` 均为 `.question`；不得因事件名是 PermissionRequest 标成 `.permission`。
- **回执失效发布**：pending 新增/移除、写失败、Stop/PostToolUse 清理都会触发 `onAnswerRouteChanged` → SessionStore publish；按钮在路由消失后无需其他会话变化即可切换为 Open 或消失。
- **普通 waiting**：`waitingForInput + promptMeta == nil` 不显示 Reply、不显示任务 Open、不进入 `⌃R` target set。
- **同 phase 迁移**：waiting→waiting 且 meta=nil 会清空旧 meta；5 处 next-pending 后 `promptMeta.toolName` 与新 active permission 一致。
- **AskUserQuestion 回退**：Claude 提问行仍有入口（Open Terminal），不能因为新判定树变成无入口。
- **⌃R 分流**：permission-only 无动作；inline question 进面板；externalOnly 执行 Open；notch opened 的各页面共用一个 owner；不测试 closed-state 全局触发。
- **Reply target**：只有 `.question && canReplyQuestion` 进入 Reply 图标与 ⌃R 面板目标；external-only question 只能成为 Open 目标。
- **可证伪 UI 决策**：SessionState / Resolver 纯函数覆盖 permission inline、permission external、question inline、question external、plain waiting 五种动作；视图层不再内联复制判定。
- **ChatView composer**：Claude 终端会话仍显示输入框；Codex/OpenCode 桌面会话才显示 Open 条；任务 Open 规则不得替换 composer。
- **宿主解析**：`terminal` / `desktop(bundle)` / provider 兜底 / pid terminal / `nil` 五条分支；Antigravity 在补齐 pid 或 bundle fallback 后能被识别；Cursor 只有在未来新增 waiting 入口时才纳入本动作矩阵；`destination` 不触发 `ps`（可用调用计数 fake 验证）。
- **宿主探测线程**：`ProcessTreeBuilder.buildTree()` 不在主线程执行；pid 变化时旧探测结果被 `hostResolvedForPid` 丢弃。
- **SessionState 重建保真**：waiting 会话发生 cwd repair、provider reducer 重解析或复制后，`promptMeta`、`host`、`hostResolvedForPid`、`pendingQuestionContext` 均不丢失。
- **启动失败**：App 不存在 → false + 日志 + notch 不关闭；`activate` 返回 error → 同上；`trae://` 分支不关闭 notch。
- **终端兜底**：iTerm/Ghostty 走 `TerminalFocusHelper`，不被强制打开 Terminal.app。
- **ChatView**：external-only permission 显示 `Waiting for approval: <tool>`；question 显示 `Waiting for your answer`；无 promptMeta 只显示 Open 条。

手工矩阵：

| 场景 | 期望 |
|---|---|
| Claude 终端 permission | 行内 Approve/Reject 生效；⌃R 无动作 |
| Claude 提问 | 保持现状入口（终端），不消失 |
| OpenCode permission | Approve/Reject/Always 生效 |
| OpenCode question | ⌃R 进作答面板 |
| Trae 提问 | 等待态 + `Open Trae`，⌃R 也走 Open |
| WorkBuddy 删除确认 | 等待态 + `Open WorkBuddy` + 横幅含 tool |
| MiniMax permission | 等待态 + `Open MiniMax Code` |
| Codex waiting | `Open Terminal` |
| App 启动失败 | notch 保持打开，日志记录失败并允许重试 |

## 8. 实施任务与依赖

1. **Task 1：状态内核**
   - 文件：`SessionState.swift`、`SessionPhase.swift`、新增对应测试。
   - 内容：`PromptMeta`、`PromptKind`、`isWaiting`、`enterWaiting(_:meta:)`、init 新字段参数、补齐 3 条 waiting 迁移。
   - 验收：waiting→processing 清空；waiting→waiting 传 nil 清空；idle→waitingForInput、waitingForInput→waitingForApproval/TerminalApproval 可达；init 直传字段保留。
2. **Task 2：prompt kind 全链路传播**
   - 文件：provider HookModels、Adapters、`SessionEvent`、`SessionRuntime`、各 reducer、`SessionStore`。
   - 验收：Claude/Antigravity AskUserQuestion 分类、Trae Notification/WorkBuddy PermissionRequest/MiniMax PermissionRequest 分类、5 处 next-pending toolName 更新。
3. **Task 3：AnswerRoute 失效发布**
   - 文件：`HookSocketServer`、`SessionRuntime`、`SessionEvent`、`SessionStore`。
   - 验收：所有新增/清理/失败点只触发一次 route-change；toolUseId 写失败不再静默。
4. **Task 4：capability 与 UI 决策 SOI**
   - 文件：新增 resolver/action 文件、`SessionMonitor`。
   - 验收：五种 `PromptAction` 纯函数覆盖；视图层后续只消费结果。
5. **Task 5：宿主与统一 Open**
   - 文件：`DesktopHostDetector`、`SessionStore`、`SessionOpener`、`ExternalAgentLauncher`、`TerminalFocusHelper` 接线。
   - 验收：五条 destination 分支、启动失败、iTerm/Ghostty 回退；destination 纯读不跑 `ps`；探测不在主线程且过期 pid 结果被丢弃。
6. **Task 6：四路径 UI 接线**
   - 文件：`SessionListView`、`ChatView`、`QuestionPanelView`、`NotchView`、`CompactQuestionActivityView`、`AppDelegate`、Question provider 注册。
   - 验收：普通 waiting 无伪 question/任务 Open、Claude question 走 Open、OpenCode question 进面板、ChatView composer 不回归、NotchView 统一消费 opened 页面 ⌃R、四处 question gate 一致。
7. **Task 7：重建保真**
   - 文件：`SessionStore` + 5 个 `resolved*Session` reducer。
   - 验收：cwd repair 后 `promptMeta`、`host`、`hostResolvedForPid`、`pendingQuestionContext` 都保留。
8. **Task 8：Antigravity 宿主证据**
   - 文件：对应 HookModels / Adapter / Event / Runtime / Provider metadata。
   - 验收：Antigravity waiting 会话实机确认 bundle id 或 pid 透传后 `destination != nil`。Cursor 当前没有 waiting 入口，只有在新增 kind 化 waiting 后才纳入本动作矩阵。

实施顺序固定为单写者串行：`1 → 2 → 7 → 3 → 5 → 4 → 6 → 8`。Task 2/3/5/7 都写 `SessionStore.swift`，Task 2/7 还同写 5 个 `*SessionStateReducer.swift`，禁止并行派发；只有新增文件与测试可在不重叠时另行并行。
