# Agent Provider 分层重构

> 状态：设计稿（Codex 与 agent-ex 已达成评审共识，待实施）
> 日期：2026-12-15
> 适用：`SessionProvider` / hook-only lifecycle / `*ChatItemAdapter` / `SessionStore.recheckAllSessions` / Provider UI 分支
> 触发：[`MiniMax 429 后长时间 processing`](../debug/2026-12-15-minimax-missed-terminal-event-stuck-processing.md)

## 1. 目标与范围

### 1.1 要解决的问题

当前 5 个 hook-only provider（Cursor / Antigravity / Trae / WorkBuddy / MiniMax）各自维护：

- 一份近似的 lifecycle reducer，共 1154 行；
- 一份近似的 chat item adapter，共 830 行；其中 Trae / WorkBuddy / MiniMax 的 476 行进入本次 projector 收口，Cursor / Antigravity 的 354 行保留专有实现；
- `SessionStore` 中一组 `apply*Lifecycle` 包装和 21 个 Provider 专属生命周期事件；
- `recheckAllSessions()` 中散落的活性判断和收尾逻辑。

重复本身只是成本；更危险的是新增 provider 时只改其中几处，导致某个终止信号或兜底策略被遗漏。MiniMax 的 429 `usage_limit` 兜底已在 2026-12-15 落地；本次是把散落实现收口为策略表 / 共享 machine，防止新增 provider 再次遗漏。

### 1.2 本次范围

本次分两类处理：

| 范围 | Provider | 目标 |
|---|---|---|
| 共享 lifecycle machine | Cursor / Antigravity / Trae / WorkBuddy / MiniMax | 删除 5 份 reducer 和 5 个 Store 包装，统一 session 创建、cwd/pid 修正、phase 转换、stop 收尾、日志与 mixpanel |
| 只共享 liveness / profile | Claude / Codex / OpenCode | 保留专有事件通道和状态处理；只共享活性策略、provider 元数据、UI 能力和注册表 |

全部 8 个 provider 都进入 `ProviderProfile` 和 `SessionLivenessPolicy`；只有上述 5 个进入 `HookLifecycleMachine`。

### 1.3 明确不做

- 不改 `HookInstaller` 的配置路径、JSON 合并规则、matcher 语义和事件安装清单。
- 不改 wire payload 解析和 provider origin 判定。
- 不把 Codex transcript、OpenCode HTTP/SSE、Claude status/history 读取塞进 lifecycle machine。
- 不引入新的等待态超时，不改变用户决策点的产品语义。
- 不改变 `ChatItemUpdate` 的 provider-normalized content 契约。

### 1.4 与 opencode 2.x 迁移的关系

opencode 走插件通道，不属于 `HookLifecycleMachine`（见 1.2 第二行），本 spec 对它的改动只有 `SessionLivenessPolicy` 与 `ProviderProfile`。两者边界必须写清：

- **2.x 是独立兼容工作流，不是本 spec 的实现阶段**（2026-12-16 实测 2.5.1：原插件加载失败 + 事件词表整体重命名，Nook 零事件）。完整契约见 [`2026-06-17-opencode-v1.17-compatibility-matrix.md`](2026-06-17-opencode-v1.17-compatibility-matrix.md) 的「2.x → 1.x 兼容契约」。
- 兼容层主要由插件完成词表和 payload 翻译，但 **Swift 侧必须允许三类最小增补**：`opencode.execution.failed/interrupted` 的终态语义、command-socket-only 时通过 command socket 发送 prompt、以及 capability 标记（禁止 2.x session 参加 4096–4098 serverPort probe/fallback）。不能再声称 `OpencodeHookAdapter` 及以下完全零改动。
- **支持口径**：双形态插件只在 1.18.29–1.19.6 与目标 2.5.1 上承诺支持；v1.15.13 / v1.17.x 只作为历史行为证据，不再作为新插件加载目标。
- **顺序约束**：§8 的 1.x opencode 列必须在 1.18.29–1.19.6 上跑（或使用等价 fixture）；2.x 兼容另建 golden fixture + 2.5.1 端到端验收。2.x 未完成前，不得用 1.x 契约通过来声称 2.x 已兼容。

## 2. 目标架构

```text
per-agent:
  hook bridge
    → WireAdapter（payload → ChatItemUpdate[] + HookLifecycleContext/HookLifecycleEvent）
    → SessionEventIngress（同批整批入队：content 在前，lifecycle 在后，FIFO）

SessionStore.process:
  先确立 owner → 回放注册前内容 → HookLifecycleMachine（Store 内部调用的有状态变换）

recheckAllSessions:
  执行 SessionLivenessPolicy

ProviderProfile:
  身份 / UI / 安装 / liveness / chat projection / capabilities
```

关键约束：

1. `HookLifecycleEvent` 不能绕过 `SessionEventIngress`。content 和 lifecycle 必须在同一个已接受的批次中按现有顺序提交。
2. `SessionStore` 必须先确立 session owner，再回放注册前内容，最后应用当前 lifecycle 事件；content 不得创建顶层 session。
3. `ProviderProfile` 必须由中心化、穷尽的构造点产生，不允许运行时字典漏项后静默回退到默认 provider。

`ChatItemProjector` 属于 WireAdapter 一侧，在同批中先产出 content；它不在 machine 下游。`HookLifecycleMachine` 是 `SessionStore.process` 内部调用的有状态变换，不是 ingress 与 Store 之间的独立流水线段。

## 3. Hook 生命周期契约

### 3.1 Context

Provider 身份、session 身份、cwd 和 pid 不属于 lifecycle case 本身，放进独立 context：

```swift
struct HookLifecycleContext: Sendable, Equatable {
    let provider: SessionProvider
    let sessionId: String
    let cwd: String?
    let pid: Int?
}
```

- `provider` 用于保留 provider mismatch 守卫，避免不同 provider 的 sessionId 碰撞。
- `pid` 由 Antigravity bridge 注入；其它 provider 默认为 `nil`。pid 只在 provider 声明支持时应用。
- pid 变化必须清空旧的 `host` / `hostResolvedForPid`，复用现有行为。
- WireAdapter 必须把空串或纯空白 cwd 归一化为 `nil`；`cwd == nil` 表示事件没有提供 cwd，不得伪造当前目录。

### 3.2 Event

替换 5 个 hook-only provider 的 21 个专属生命周期 case：

```swift
enum HookLifecycleEvent: Sendable, Equatable {
    case sessionStart
    case processingStarted
    case waitingForInput(meta: PromptMeta)
    case compactingStarted
    case stopped(outcome: StopOutcome)
    case sessionClosed
}

enum StopOutcome: Sendable, Equatable {
    case completed
    case failed(message: String?)
    case cancelled
    case appClosed
    case unknown(raw: String?)
}
```

`SessionEvent` 只增加一个入口：

```swift
case hookLifecycle(HookLifecycleContext, HookLifecycleEvent)
```

`sessionClosed` 与现有通用 `SessionEvent.sessionEnded` 不同：

- `hookLifecycle(..., .sessionClosed)`：结束 provider 侧会话/执行，保留可查看的 session 和 chat history。
- `SessionEvent.sessionEnded`：现有通用移除路径，会删除 session。

两者不得合并，也不得互相转发。生命周期 machine 只产生前者。

### 3.3 事件归一化职责

WireAdapter 负责把 provider 原始字段归一化为 `StopOutcome`，machine 不再理解 provider 原始字符串：

| Provider | 当前输入 | 归一化 |
|---|---|---|
| Cursor | `status == nil/completed/error/aborted` | `.completed` / `.failed(nil)` / `.cancelled`；未知值保留 `.unknown(raw:)` |
| Cursor | `SessionEnd` | `.sessionClosed` |
| Antigravity | `terminationReason == USER_CANCELED` | `.cancelled` |
| Antigravity | `terminationReason == ERROR` 或非空 `errorSummary` | `.failed(message:)` |
| Antigravity | 其它 termination reason | `.completed` |
| WorkBuddy | `PostToolUseFailure` / `status == error` | `.failed(nil)` |
| MiniMax | `SessionEnd` | `.appClosed` |
| Trae / WorkBuddy / MiniMax | 其它 stop / null status | `.completed` |

所有 raw 字段归一化前先 `trimmingCharacters(in: .whitespacesAndNewlines)` 并做大小写折叠：`status` → lowercased，`terminationReason` → uppercased。adapter 可以保留 raw status 用于 debug log，但 state machine 不得依赖字符串比较。

**StopOutcome 效果表**是 adapter 与 machine 的唯一基准，Phase 0 按此建断言：

| outcome | phase | completionNotificationAt | dangling tool 终态 | toolTracker.inProgress |
|---|---|---|---|---|
| `.completed` | idle | `now` | `.success` | 清空 |
| `.failed` | idle | `nil` | `.error` | 清空 |
| `.cancelled` | idle | `nil` | `.interrupted` | 清空 |
| `.appClosed` | idle | `nil` | `.success` | 清空 |
| `.unknown(raw:)` | idle | `nil` | `.success`（保持 Cursor 现状） | 清空 |

Antigravity 同时命中 `ERROR` 与 `USER_CANCELED` 时 **error 优先**。`sessionClosed` 不套用 stop 的 completion 语义：仅在 `canTransition(to: .idle)` 成立时置 idle，**不修改** `completionNotificationAt`，dangling tool 置 `.interrupted`，并清空 `toolTracker.inProgress`。

### 3.4 共享状态转换

`HookLifecycleMachine` 统一承担：

- provider mismatch 拒绝；
- cwd 修正；
- session 创建和 `registerNewSession` 调用；
- `lastActivity` 更新和 `completionNotificationAt` 的逐事件处理；
- phase 转换；
- dangling tool 收尾；
- `stopped` / `sessionClosed` 时清空 `toolTracker.inProgress`；
- `<provider>-lifecycle` 日志前缀（保留现有 grep 入口）；
- mixpanel `Session Started`，触发条件为 `wasMissing && result.session != nil`；
- pending chat item 的注册前回放。

`completionNotificationAt` 的事件语义必须逐条保留：

- `sessionStart` / `processingStarted` / `waitingForInput` / `compactingStarted`：置 `nil`；
- `stopped`：按 StopOutcome 效果表置位；
- `sessionClosed`：不修改，避免取消 Cursor 已排队的完成提示；
- fast evidence / quiet expiry：置 `nil`。

关键差异必须显式配置，不能靠“大多数 provider 一样”推断：

| 差异 | 取值 |
|---|---|
| cwd 修正 | Trae / WorkBuddy / MiniMax：空值或 `"/"` 视为未解析；Cursor / Antigravity：只有空值视为未解析 |
| SessionStart 遇到 active phase | 5 个 hook-only provider 都保留 active phase，不重置 |
| pid | 只有 Antigravity 应用 context.pid |
| compacting | 只有 Cursor 产生 `.compactingStarted` |
| session close | 只有 Cursor 产生 `.sessionClosed` |
| stop 的工具终态 | 见 §3.3 StopOutcome 效果表；outcome 决定，无 provider 分叉 |

### 3.5 Ingress 顺序

每个 hook-only provider 的 socket batch 固定按以下顺序提交：

```text
[realtimeChatItemBatch?] → [hookLifecycle]
```

要求：

- 不得为 lifecycle event 单独创建 Task；
- 不得绕过 `SessionEventIngress` 直接调用 `SessionStore`；
- 同一批次必须整批入队，不能拆成两个并发批次；
- 注册前内容具体属于哪个 provider，继续使用 `(provider, sessionId)` 作为缓存身份。

## 4. ChatItemProjector

### 4.1 统一范围

Trae / WorkBuddy / MiniMax 的 adapter 统一由 `ChatItemProjector` 生成 `ChatItemUpdate`：

- user prompt；
- PreToolUse running tool；
- PostToolUse completed tool；
- WorkBuddy `PostToolUseFailure` error tool；
- Stop 的 assistant text；
- provider-scoped stable ID；
- `provider` 字段和 message timestamp。

Projector 接收 provider descriptor，不接收 UI tint。颜色、图标和 spinner 属于 `ProviderPresentation`，不得进入内容投影层。Phase 4 可以使用与 `ChatProjectionProfile` 同构的临时配置，Phase 5 再搬入 profile，不改语义。

### 4.2 保留专有实现

- Antigravity / Cursor 的差异较大，保留各自 adapter，只要求输出标准 `ChatItemUpdate`。
- Claude / Codex / OpenCode 的 transcript、history、live stream 和特殊 block 解析不迁移到 projector。
- Hook placeholder 是否创建仍由 ordering / data-source 策略决定；不能只看 provider 名字打补丁。

## 5. SessionLivenessPolicy

### 5.1 目标

`recheckAllSessions()` 只负责执行策略，不再写 provider 专属 `if` 链。每条策略必须同时描述“何时判定”和“判定后做什么”。

```swift
struct SessionLivenessPolicy {
    var idleExpiration: TimeInterval?
    var fastEvidence: [FastEvidenceRule]
    var processExit: ProcessExitPolicy
    var quietExpiry: [QuietExpiryRule]
    var sync: SyncPolicy?
    var lateEventGuard: TimeInterval?
}
```

`LivenessEffect` 至少包含：

```swift
struct LivenessEffect {
    let phase: SessionPhase
    let toolResolution: ToolResolution
    let clearInProgressTracker: Bool
    let recordLateEventGuard: Bool
}
```

其中 `toolResolution` 必须区分：

- 不改 chat item；
- running / waitingForApproval → interrupted；
- Codex terminal-error 的专有收尾；
- 保留现有工具状态。

Codex transcript terminal error 的 `LivenessEffect` 同时设置 `recordLateEventGuard = true`，等价于现有 `markCodexSessionStopped`；quiet expiry 不设置该标记。

`sync` 与 `lateEventGuard` 是 provider 级策略字段，但触发点是分离的：

- recheck 侧只做周期性 sync 调度、以及 guard 存储的过期剪枝；
- `shouldDropLateCodexEvent` 的 7 个调用点、以及 hook 事件到达时的 sync 触发仍留在事件处理函数；
- 同一个 `SessionLivenessPolicy` 是单一事实源，但 Phase 1 不得把事件侧检查搬进 `recheckAllSessions()`。

`recheckAllSessions()` 的求值顺序必须保持现有行为：

入口副作用：先 prune `earlyChatItemBuffer`（不使用 `drain`，不会触发回放），并清理过期的 late-event guard。进入 session 循环后按以下顺序执行：

① `phase == .ended` → 删除 session → ② `idleExpiration` → ③ Codex transcript terminal error → Codex active quiet expiry → ④ process exit → ⑤ OpenCode quiet expiry → ⑥ hook-only quiet expiry → ⑦ Claude status idle → ⑧ sync 调度。

单条规则命中后沿用现有 `continue` 语义：删除类与转换类命中后都不再执行后续规则。

### 5.2 8 个 provider 的活性矩阵

| Provider | 快证据 | 静默窗口 active / tool | 参与静默判定的 phase | pid 退出 | idle 回收 | 同步/迟到事件 |
|---|---|---:|---|---|---|---|
| Claude | `.claudeStatusIdle(pid)` | — | active | 删除 session | — | processing / waitingForApproval 周期性 file sync |
| Codex | `.codexTranscriptTerminalError` | 90 / 600 | active | 忽略 | 600s（idle） | transcript sync，保留 10s idle grace；Stop 后 10s 内丢迟到事件 |
| OpenCode | — | 90 / 600 | active、waitingForApproval、waitingForTerminalApproval | 删除 session | — | — |
| Cursor | — | 180 / 1800 | active | 忽略（事件无 pid） | — | — |
| Antigravity | — | 180 / 1800 | active | 忽略（pid 仅用于 host，不拥有 session 生命周期） | — | — |
| Trae | — | 180 / 1800 | active | 忽略 | — | — |
| WorkBuddy | — | 180 / 1800 | active | 忽略 | — | — |
| MiniMax | — | 180 / 1800 | active | 忽略 | — | — |

规则：

- `waitingForInput` 默认不过期，用户决策点优先。
- 只有 OpenCode 的 approval waiting 沿用现有 600s 静默窗口。
- extended window 条件按 provider 显式配置，不得统一：
  - Codex：仅 `hasRunningTools`（chat item，不含 tracker）；
  - OpenCode：compaction / waitingForApproval / waitingForTerminalApproval / `hasRunningTools` / `toolTracker.inProgress` 非空；
  - 5 个 hook-only：`hasRunningTools` / `toolTracker.inProgress` 非空。
- hook-only 的工具窗口取 1800s 而不是 opencode 的 600s：它们在 `PreToolUse` / `PostToolUse` 之间**零事件**，
  「工具在跑」本身就是活性正证据；600s 会把 10 分钟以上的 build 误判成 idle 并留下假的 interrupted 行。
  600s 之所以对 OpenCode 成立，只因为它的 SSE 事件流会持续心跳。
- quiet expiry 不发送 completion notification，并把 `completionNotificationAt` 置 `nil`。
- `fastEvidence` 只有在 provider / phase / pid 条件成立时才读取。

### 5.3 收尾效果矩阵

| 触发 | phase | completionNotificationAt | chat tool | tracker |
|---|---|---|---|---|
| `.ended` 防御性分支（当前无生产者；保留为 3 行防御逻辑） | 删除 session | 无 | 随 session 删除 | 随 session 删除 |
| Claude status idle | idle | 置 `nil` | 保留 | 清空 |
| Codex transcript terminal error | idle | 置 `nil` | 专有：waiting → interrupted，running → success | 清空 |
| Codex quiet expiry | idle | 置 `nil` | 保持现有行为，不改 chat item | 清空 |
| OpenCode quiet expiry | idle | 置 `nil` | running / waitingForApproval → interrupted | 清空 |
| 5 个 hook-only quiet expiry | idle | 置 `nil` | running / waitingForApproval → interrupted | 清空 |
| process exit policy `.remove` | 删除 session | 随 session 删除 | 随 session 删除 | 随 session 删除 |

已知遗留：hook-only provider 的 `waitingForInput` 与 `waitingForApproval` 都仍由后续 provider 事件解除；quiet expiry 只覆盖 `isActive`，本重构不增加自动超时。

### 5.4 已锁定的 process-exit 决策

- Cursor：`processExit = .ignore`。当前规则因事件无 pid 而实际不生效，改为显式 `ignore`，避免误以为有进程回收保护。
- Antigravity：`processExit = .ignore`。bridge 注入的 pid 用于 host 解析和展示，不证明桌面 app 的子进程就是 session owner。
- Claude / OpenCode：继续删除 session。
- Codex / Trae / WorkBuddy / MiniMax：继续忽略 pid 退出。

## 6. ProviderProfile

### 6.1 组成

`SessionProvider` 只保留身份和持久化 raw value；其它知识拆成小的、可测试的描述：

```swift
struct ProviderProfile: Sendable {
    let identity: ProviderIdentity
    let presentation: ProviderPresentation
    let installation: ProviderInstallation
    let lifecycle: HookLifecycleProfile?
    let liveness: SessionLivenessPolicy
    let chatProjection: ChatProjectionProfile?
    let capabilities: ProviderCapabilities
}
```

职责边界：

- `ProviderIdentity`：display name、默认目录、desktop app。
- `ProviderPresentation`：图标、tint、settings row、activity 文案。
- `ProviderInstallation`：launch / toggle 时调用哪个 installer；安装规则仍在 installer 内部。
- `HookLifecycleProfile`：cwd/pid 行为和该 provider 支持的事件集。
- `SessionLivenessPolicy`：`recheckAllSessions()` + 事件准入共用的 provider 级策略。
- `ProviderCapabilities`：inline reply、权限回复、open app、composer、host 检测等行为。
- `AgentPathsResolver` 的 provider 路径解析继续由 installation / identity 描述驱动，不留在散落的 UI switch。
- `ChatProjectionProfile` 单独声明 projector 选择、工具名映射和 ordering-derived `needsHookPlaceholders`。

### 6.2 注册与完整性

注册表不能使用“查不到就返回默认 profile”的实现。推荐保留一个中心化穷尽构造点：

```swift
extension SessionProvider {
    var profile: ProviderProfile {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .opencode: .opencode
        case .cursor: .cursor
        case .antigravity: .antigravity
        case .trae: .trae
        case .workbuddy: .workbuddy
        case .minimax: .minimax
        }
    }
}
```

这样新增 case 时编译器会报错。另加一个 `CaseIterable` 完整性测试，防止未来改成字典后出现运行时漏项。

## 7. 迁移阶段

每阶段独立提交、独立回滚；退出条件即验收标准。

| 阶段 | 范围 | 退出条件 |
|---|---|---|
| 0 | 建立 provider × scenario 契约矩阵，不改生产行为 | 1.x/通用 provider 关键行为在现有代码可重复验证；2.x 由独立兼容工作流的 golden fixture 验证，不在本阶段承诺 |
| 1 | `SessionLivenessPolicy` + 单一 `recheckAllSessions()`；先使用中心化临时 liveness 配置 | 全量测试绿；每个静默阈值、求值顺序和收尾效果只出现在策略表；事件侧 sync / late-event guard 不移位 |
| 2 | 引入 `HookLifecycleContext` / `HookLifecycleEvent` / `StopOutcome`；5 个 hook adapter 和 Runtime mapper 改产新事件；Store 做临时 provider 分派与 outcome → 旧 reducer Event 反向映射；旧 21 个 case 保留为无生产者死代码 | 5 个 hook-only provider 行为矩阵不变；本阶段对 Claude/Codex/OpenCode 的现有 1.x 通道零改动（2.x 增补走独立兼容工作流）；ingress FIFO / 批次顺序全绿 |
| 3 | `HookLifecycleMachine` 接收 5 个 hook-only provider；删除 5 个 reducer / 5 个 `apply*Lifecycle` 包装 / 21 个旧 case 及其 description 分支与 `process*` 分派；迁移直接引用 reducer 的测试 | 契约矩阵全绿；全仓不再引用 `*SessionStateReducer`；无 `case .trae` 类 lifecycle switch |
| 4 | `ChatItemProjector` 收口 Trae / WorkBuddy / MiniMax，删除 3 个近同 adapter | ChatItem contract test 覆盖 §8 第 11 条 + 现有 adapter fixture 全绿 |
| 5 | `ProviderProfile` 注册表 + UI / installer / settings / liveness 收口 | 全仓 `switch provider` 只保留在专有通道、中心化 profile 构造点和声明式能力判断；profile 完整性测试通过 |
| 6（可选） | Installer 模板化 | 新增同协议 agent 不再复制完整 installer |

Phase 2 的反向映射要求：

- 所有 provider 的 phase 事件按同名映射；旧 Event 的 `cwd` 是非可选 `String`，桥接时必须写成 `context.cwd ?? ""`，不得把空值伪造为 `/`。
- Cursor `.sessionClosed` → 旧 `.sessionEnd`；`.compactingStarted` → 旧 `.compactingStarted`。
- Cursor `.cancelled` → 旧 `.stop(status: "aborted")`；`.unknown(raw)` → 旧 `.stop(status: raw)`；`.failed` → `"error"`；`.completed` → `nil`。
- Antigravity `.failed(message)` → 旧 `.stop(terminationReason: "ERROR", error: message, pid:)`；`.cancelled` → `"USER_CANCELED"`；`.completed` → `nil`。
- MiniMax `.appClosed` → 旧 `.stop(status: "ended")`；`.failed` → `"error"`；`.completed` → `nil`。
- Trae / WorkBuddy `.failed` → `"error"`；`.completed` → `nil`。

Phase 2 还必须先给 `SessionEventIngressTests` 的 `label()` 增加 `hookLifecycle` 分支，使 FIFO / generation 测试在旧 case 尚未删除时即可覆盖新事件；Phase 3 再删除旧分支。

Phase 3 / Phase 4 使用与 `HookLifecycleProfile` / `ChatProjectionProfile` 同构的临时 per-provider 配置。Phase 5 只把这些配置搬进 `ProviderProfile`，不得改变语义。禁止在 Phase 3 内把临时 `switch provider` 散落到本表之外。

Phase 3 测试迁移必须显式包含：

- `CursorSessionStateReducerTests` 整文件并入 machine 契约测试后删除。
- Antigravity / Trae / WorkBuddy / MiniMax `*AdapterTests` 中原 reducer 段迁入契约测试；wire adapter fixture 段保留。
- `SessionEvent` 的旧 description 分支和 Store 的旧分派同步删除，保证阶段末可编译。
- `SessionEventIngressTests`：FIFO / generation / 拒绝路径改用 `hookLifecycle(HookLifecycleContext, HookLifecycleEvent)` 重新表达，保留断言，不得整文件删除（承载 §8 第 10 条）。
- `SessionStoreRegistrationTests`：`.cursorSessionStarted` / `.cursorProcessingStarted` / `.cursorStopped` / `.cursorSessionEnded` 改为 `hookLifecycle` 等价事件，保留「回放只发生一次」「首条 stop 注册并收尾 buffered tool」「缺 session 的 sessionClosed 不注册」三条断言（承载 §8 第 12 条）。

Phase 3 退出条件必须是可搜索验证的：`rg -n "cursorStopped|traeStopped|workbuddyStopped|minimaxStopped|antigravityStopped|cursorSessionEnded|cursorCompactingStarted" Nook NookTests` 为空。

## 8. Phase 0 契约矩阵

“8 个 provider 跑同一套断言”不成立，因为专有通道和 hook-only 状态机不同。契约测试应按 provider × scenario 生成，但共享同一套测试语法。

至少覆盖：

1. SessionStart 在 idle / processing / waiting 状态下到达。
2. duplicate Stop、Stop 后迟到 ToolUse、Stop 后迟到 SessionStart。
3. completed / failed / cancelled / appClosed / unknown 的 completion、phase、tool 终态。
4. `waitingForApproval` 与 `waitingForInput` 的不同超时语义。
5. running tool 和 tracker in-progress 的 extended quiet window。
6. Cursor SessionEnd 保留 session；通用 `sessionEnded` 删除 session。
7. cwd 为空、cwd 为 `"/"`、session 已有 cwd 的修正矩阵。
8. Antigravity pid 注入、pid 变更后的 host 失效、无 pid provider 的 process-exit 忽略。
9. Claude status idle、Codex transcript terminal error、OpenCode approval quiet expiry。
10. 同一 batch 内 content → lifecycle 顺序，以及注册前内容回放顺序。
11. ChatItem ID 稳定、tool pair 配对、错误状态、ordering 和 provider 归属。
12. lifecycle 事件先于 session 存在：首条即 `stop` / `processingStarted` / `waitingForInput` / `sessionStart` 时创建 session、回放注册前内容并 track `Session Started`；Cursor `sessionClosed` 到达不存在的 session 时忽略且不创建、不 track。
13. `.ended` 防御性删除分支、Codex idle 600s 回收、process-exit 与 quiet / fast-evidence 的命中优先级。
14. opencode 2.x 翻译 golden fixture：每个 2.x source event 产生矩阵规定的一到多条兼容事件，且顺序稳定。
15. 2.x `session.inbox.enqueued` 产生 user prompt，`session.renamed` 更新 title，`session.step.ended(finish=stop)` 触发 assistant final flush。
16. 2.x `session.execution.failed/interrupted` 产生 failed/interrupted 终态，不发 completion notification；retry/compaction 期间不会在 90s 被误回收。
17. 2.x permission reply 通过 command socket 完成真实回写；form reply 在 transport 未证实前保持 blocked；共享 pid 下按 sessionID/directory 路由；command-socket-only capability 下 prompt 走 command socket。

第 14–17 条的 owner 是独立的 2.x 兼容工作流；本 spec 的 Phase 0 只登记这些场景，不把它们算作 1.x/通用 provider 的 Phase 0 退出条件。OpenCode 的 execution outcome（completed/failed/interrupted）是专有通道类型，不与 hook-only 的 `StopOutcome` 强制共用一个枚举；实现可以复用，但契约边界保持独立。

测试边界：

- Pure machine 测试覆盖 phase/outcome。
- Store 测试覆盖 session 创建、注册、回放、provider mismatch。
- Runtime/ingress 测试覆盖 FIFO 和批次顺序。
- 至少保留现有 provider adapter fixture 测试，不把专有 wire 行为交给通用 projector 测试。
- opencode 1.x 列在 1.18.29–1.19.6 上运行；2.x 列使用独立 golden fixture，并至少在真实 2.5.1 跑一次用户 prompt、工具成功/失败、权限回复、问答渲染/映射（回写按 blocked 标记）、retry、静默兜底和结束通知。

## 9. 新增 agent 准入清单

1. `*HookInstaller`：配置路径、事件清单、合并规则、卸载/幂等安装。
2. `*HookModels` / `*HookAdapter`：origin 负例、wire 解析、`HookLifecycleContext` + `HookLifecycleEvent`。
3. `ProviderProfile`：identity、presentation、installation、liveness、chat projection、capabilities。
4. 如果事件语义不同，先扩展 `StopOutcome` / `HookLifecycleEvent`，不要在新 provider 内复制状态机。
5. 契约矩阵逐项登记；缺失场景显式标为 `unsupported`，不能沉默跳过。
6. 全量测试、Debug 构建、真实 app 配置安装和一次真实会话验证。

## 10. 验收标准

- 5 个 hook-only provider 的 reducer 和 Store 包装删除后，行为矩阵不变。
- `recheckAllSessions()` 中不再出现 provider 专属阈值、provider 专属收尾 if 或 inline 静默常量。
- `SessionEventIngress` 仍保证 content → lifecycle、跨 provider FIFO 和注册前回放。
- `sessionClosed` 不会误删 session；通用 `sessionEnded` 的删除语义保持不变。
- 新增 `SessionProvider` case 时，中心化 profile 构造点编译失败或完整性测试失败，不能静默 fallback。
- OpenCode 支持口径明确为 1.18.29–1.19.6 + 2.5.1 目标；v1.15.13 / v1.17.x 不再被新插件加载矩阵误标为支持。
- 2.x golden fixture、失败/中断、permission reply、form 渲染/映射与 blocked 状态、capability-gated prompt send、retry/compaction 活性全部通过，才可声明当前兼容范围；form 回写在 transport 证实前不得写成已支持。
- 全量 NookTests 通过；如执行真实 provider 手测，单独记录已验证的 provider/版本和未覆盖项。

## 11. 风险与限制

- **Phase 3 风险最高**：状态机合并最容易把 provider 差异压平。必须依赖 Phase 0 场景矩阵和第 2 阶段的事件契约。
- **registry 降低编译期保障**：任何“未知 provider 用默认值”的实现都不可接受。
- **专有通道继续存在**：Claude / Codex / OpenCode 不会因为 profile 化而变成同一数据源。
- **provider 协议会漂移**：OpenCode 兼容性、hook event 名称和 payload 仍需按各自兼容文档复测。
- **2.x 不是“插件层纯翻译”**：失败/中断终态、command-socket prompt send 和 serverPort probe 抑制必须触碰 Swift 侧；若坚持 Swift 零改动，只能得到不完整兼容。
- **测试环境差异**：worker 报告、真实 app 手测和主会话验证分开记录，不能互相替代。

## 12. 评审记录

本稿经过三轮 agent-ex 只读 review 与 Codex 逐条复核，评审轮次与结论如下：

| 轮次 | agent-ex task | 结论 |
|---|---|---|
| 1 | `task_mxohaf7e_7b4b09` | `需修订后复审`；发现 1 个 P0、11 个 P1，均已逐条对照源码采纳 |
| 2 | `task_mxoic5xv_9bfd7e` | 第一轮 P0/P1 已实质关闭；新增 1 个 Phase 3 测试迁移 P1 |
| 3 | `task_mxoike17_9099fa` | 无剩余 P0/P1，无新增阻塞性矛盾，判定 `可进入实施` |

双方最终共识：

- 只统一 5 个 hook-only provider 的 lifecycle machine；Claude / Codex / OpenCode 保留专有通道。
- 全部 8 个 provider 进入 liveness 策略和 ProviderProfile。
- `HookLifecycleContext + HookLifecycleEvent + StopOutcome` 必须经过 `SessionEventIngress`，并保留 content → lifecycle 顺序。
- `sessionClosed` 与通用 `sessionEnded` 分离；成功 stop 必须保留 completion notification 语义。
- liveness 的阈值、phase、evidence、求值顺序和收尾效果共同构成契约，不能只抽阈值。
- ProviderProfile 使用中心化穷尽构造点，不允许未知 provider 静默 fallback。
