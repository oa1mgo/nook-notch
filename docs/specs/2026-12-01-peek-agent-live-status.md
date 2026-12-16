# Peek 通知：连体条 + Agent 实时状态 — 设计

> 状态：draft v5（2026-12-07 补：多 Agent 自动轮播、未解析 cwd 的 `/` 修复）
> 关联代码：`Nook/Core/NotchActivityCoordinator.swift`、`Nook/UI/Views/NotchView.swift`（peek 段）、`Nook/UI/Components/PanelAnimationContract.swift`
> 前置实现：⌃⌘K peek + 连体布局 + 音乐进度条（已合入 main 的 wip commit，本 spec 把它作为基线）

## 1. 基线（已实现，不再讨论）

- **连体布局**：peek 在 `notchLayout` 的 VStack 内、`headerRow` 之后（NotchView.swift:736-739），黑色 NotchShape 向下延伸一段，底部圆角沿用闭态 `animatedBottomCornerRadius`。行高固定 26pt，宽锁 `closedContentWidth`（NotchView.swift:1364）。
- **内容三分支**（peekNotificationView，NotchView.swift:1341；分支 1345/1350/1360）：
  - `.musicStatus` + 音乐卡片可见 → 进度条（`TimelineView(.periodic(by: 1))` 投影 `currentTime`，`musicManager.artworkGradient` 上色，左对齐封面 x=7，右侧 `已播 / 总时长`）
  - `.musicStatus` + 音乐卡片被 Agent 挤掉 → 单行 `peekMusicRow`（18pt 封面 + `Title  Artist` + 频谱；§4.6）
  - `.agentStatus` → 图标 + 文案（`allowsHitTesting(false)`，1365）
- **事件**：切歌 `handleTrackChange`（1535）、完成 `showAgentCompletionPeek`（1524）、手动 `handleTogglePeek`（1473）。
- **数据**：`PeekNotification{ show, type, message, icon, persistent, duration, provider }`（NotchActivityCoordinator.swift:43-55）；`schedulePeekHide()`（205-222）先判 `persistent` 再按 `duration` 计时。
- **时长**（review F2 校正）：agent status peek 2s（NotchView.swift:1517）；音乐 peek / 完成 peek 3s（1505 / 1528）。

## 2. 问题

- **P1**：Agent 占住 header 时，peek 只有 `"Agent running"`，没有信息量。
- **P2**：多 Agent 并发时没有选择策略——`showAgentStatusPeek` 取 `activeProcessingProviders.first`（1510），其他 Agent 永远看不到。
- **P3**：peek 是 2-3s 瞬时的，而「正在做什么」是持续信息。手动唤出读不完，期间状态变化也不更新。

## 3. 目标 / 非目标

**目标**

- G1：Agent view 时 peek 显示**一句话实时状态**（`Thinking…` / `Running command` / `Editing file` / `Waiting for approval` / `Compacting…`）。
- G2：多 Agent 有确定策略 + 可查看其他 Agent。
- G3：生命周期明确：手动唤出 → 常驻可读；事件触发的临时 peek 仍按各自 `duration`。

**非目标**

- 不做多行（每个 Agent 一行）。
- 不做可点击的 ⏮/⏭ 控件（peek 当前不可点，开交互层是独立改动）。
- 不新增 provider 数据采集；只用现有 `SessionState`。
- 不改 header 图标轮播（`carouselTimer` 2s）与展开面板内的会话列表。

## 4. 设计

### 4.1 状态文案派生（纯函数，可单测）

新增 `Nook/Core/PeekStatusResolver.swift`（`Nook/` 与 `NookTests/` 均为 PBXFileSystemSynchronizedRootGroup，pbxproj:41-46 / 48-51，新增 .swift 无需改 pbxproj）：

```swift
enum PeekStatusResolver {
    /// 单会话 → 一句话状态。
    static func describe(_ session: SessionState) -> String

    /// 正在工作/等审批的会话，按最近活动倒序（稳定排序）。
    static func activeSessions(in instances: [SessionState]) -> [SessionState]

    /// 刷新用：cursor 在列表中 → 该会话；否则最近活动者。
    static func current(in instances: [SessionState], cursor: String?) -> Target?

    /// ⌃⌘K 轮换用：cursor 在列表中 → 下一个；已在队尾 → nil（= 关闭）；
    /// cursor 为 nil 或已失效 → 第一个。
    static func next(in instances: [SessionState], cursor: String?) -> Target?

    struct Target: Equatable {
        let session: SessionState
    }
}
```

> `Target` 不携带 `activeCount`（review-2）：`+N` 由视图用同一活跃谓词对 `instances` 计数，避免两份状态不同步。

> `Target` / `describe` / 两个选择函数**必须是 internal**（不得 private/fileprivate），否则 `@testable import Nook` 无法测试（既有模式：NookTests/SessionStateTests.swift:1-2）。

`describe` 映射表（只覆盖 resolve 可达的四类活跃态）：

| 条件 | 文案 |
|---|---|
| `phase.isWaitingForApproval \|\| phase.isWaitingForTerminalApproval` | `Waiting for approval` |
| `phase == .compacting` | `Compacting…` |
| `phase == .processing` + `toolTracker.inProgress` 非空 | 取 `startTime` 最新的 tool，按下方动词表 |
| `phase == .processing` + 无 inProgress | `Thinking…` |

> approval 两态带关联值（SessionPhase.swift:149/153），**禁止**写 `phase == .waitingForApproval`，必须用现成的 `isWaitingForApproval` / `isWaitingForTerminalApproval`（266/274，现有用法 NotchView.swift:143）。
> `waitingForInput` / `idle` / `ended` 不会进入 `activeSessions`，`describe` 与测试**不覆盖**这三态（避免死代码/死测试）。

tool 动词映射（未命中回退 `Running <name>`，name 截断到 **12** 字符以控制宽度）：

| tool | 文案 |
|---|---|
| `Bash` / `BashOutput` | `Running command` |
| `Edit` / `Write` / `MultiEdit` / `NotebookEdit` | `Editing file` |
| `Read` | `Reading files` |
| `Grep` / `Glob` | `Searching` |
| `Task` | `Delegating` |
| `WebFetch` / `WebSearch` | `Browsing` |

**事实依据**

- `ToolInProgress` 只有 `{ id, name, startTime, phase }`（SessionState.swift:284-289），无文件路径 → 只能写 `Editing file` 粒度。
- `toolTracker.inProgress` 五个 provider 全部可达：claude `SessionStore.swift:1970`（hook → processHookEvent:502 → processToolTracking:1949）；codex `729`/`789`；opencode / cursor / antigravity 经 `realtimeChatItemBatch → SessionStore.swift:1682`（complete 1698）。
- `ToolEventProcessor.processPreToolUse`（ToolEventProcessor.swift:27）是**无调用方的死代码**，不得作为数据来源引用。
- 工具名大小写因 provider 而异（Claude `Bash` vs opencode `bash`），映射必须 `lowercased()` 后匹配。

**2026-12-03 调整：live peek 主文案改为会话名**

实测 opencode 的 live peek 显示 `Running bash`（小写工具名未命中映射，且信息量低），用户要求改为会话名：

- 新增 `PeekStatusResolver.liveLabel(_:)`：approval 两态 → `Waiting for approval`（必须可行动，优先级最高）；否则取 `conversationInfo.summary` → `firstUserMessage` → `projectName`（均 trim 且非空）；都为空才回退 `describe(_:)` 的状态文案。
- **opencode 标题采集**：opencode 的 `session.created` / `session.updated` 的 `info.title` 才是会话名，之前没有落库，导致退化显示 cwd 目录名（如 `agent-ex`）。新增 `OpencodeSessionEvent.sessionTitle` → `SessionEvent.opencodeSessionTitle` → `SessionStore.processOpencodeSessionTitle`，写入 `conversationInfo.summary`（opencode 其他更新路径都保留 summary，不会被覆盖）。
- 与完成 peek 的 `completionLabel`（summary → projectName → `Finished`）保持一致，⌃⌘K 轮换时不同会话可区分。
- 文案颜色：2026-12-03 由 `white.opacity(0.85)` 调暗为 `white.opacity(0.65)`，与 `+N`（0.45）形成层级。
- 自动收回：live peek 改为 `duration: 3.0, persistent: false`，3s 后由 `schedulePeekHide()` 收回；live 判定改用 `livePeekCursor != nil`（见 §4.3）。多 Agent 时由轮播先一步接管（§4.2）。
- 代价：有会话名时不再展示 `Thinking…` / `Editing file` 等过程态；approval 仍然单独保留。

**2026-12-07 调整：未解析 cwd 不得渲染成 `/`**

- 现象：完成 peek 只显示一个 `/`（WorkBuddy 会话）。根因链：`SessionStart(source=resume)` 的 payload **没有 cwd** → 解析时兜底到 `FileManager.default.currentDirectoryPath`，而 Nook 由 `open` 启动、进程 cwd 就是 `/` → `projectName = URL(fileURLWithPath: "/").lastPathComponent` = `/`；reducer 只在 `cwd.isEmpty` 时更新，`/` 永远修不回来。
- 修复（三处 + 回归测试）：
  1. `TraeHookEnvelope` / `WorkBuddyHookEnvelope` 的 `cwd` 缺失时返回 `""`，**不再**用进程 cwd 兜底；
  2. 两个 reducer 把 `"/"` 视同未解析（`cwd.isEmpty || cwd == "/"`），后续带 cwd 的事件可修正并重算 `projectName`；创建会话时不从 `/` 生成项目名；
  3. `liveLabel` / `completionLabel` 都拒绝空串与 `"/"`，`completionLabel` 补上 `firstUserMessage` 兜底（与 live 一致），全空返回 `Finished`。
- 测试：`WorkBuddyAdapterTests.testReducerReplacesUnresolvedCwdAndSlashProjectName`。

### 4.2 多 Agent 策略：最新活动优先 + ⌃⌘K 轮换

`activeSessions(in:)`：

1. 过滤 `phase ∈ {processing, compacting}` **加上两个 approval 态**（与 header 的 `isProcessing || hasPendingPermission` 对齐，NotchView.swift:887；否则 `Waiting for approval` 永远不可达）。
2. **排序：approval 态置顶**（需要用户动作，优先级最高），组内按 `lastActivity` 倒序；同值按 provider 优先级（claude > codex > opencode > cursor > antigravity），再按 `stableId` 兜底，保证顺序稳定。
   - 为什么需要置顶（review-2）：等审批期间 `lastActivity` 冻结（SessionStore:481/845/1356），纯按活动时间会被持续干活的会话永久压住。
   - 边界：opencode 的 approval 静默 600s 后转 `.idle`（SessionStore:116、2940-2966），之后离开活跃集合——`Waiting for approval` 最多可展示 10 分钟，属上游行为，不在本 spec 修复。
3. 五个 provider 的 `lastActivity` 都随 tool 事件刷新（claude SessionStore:481；codex 725/785；其余 1624），无系统性偏向；**不能**依赖 `instances` 顺序（publishState 按 projectName 排序，SessionStore:3043-3050）。

选择语义（review D1：拆成两个函数，避免「刷新」与「轮换」互相污染）：

- 刷新（live peek 可见期间 instances 变化）→ `current(in:cursor:)`：cursor 在 → 返回它；否则第一个。
- ⌃⌘K → `next(in:cursor:)`：cursor 在 → 下一个；**已在队尾 → nil**（调用方关闭并清 cursor，review-3 N1：不做回绕，否则「再按一次关闭」的分支永远不可达）；cursor 为 nil 或失效 → 第一个。
  - 代价：单个 Agent 时按一次开、再按一次关；多 Agent 时走完一遍后不会自动回到第一个（需关闭后重开）。

渲染（26pt 行内，review D5/M1：统一为 1 图标 + `+N`）：

```
[AgentIcon 12pt] +2   Running command
```

- 主图标 `AgentIcon(provider:size:12,color:SessionLoadingStyle.tint(for: provider))`，与 header、会话列表共用 provider 色
- `activeCount > 1` 时图标右侧 9pt `.white.opacity(0.45)` 显示 `+\(activeCount - 1)`
- 文案 11pt medium，**尾截断**；`+N` 与图标固定宽度、永不截断（宽度预算：`closedContentWidth` 185-230pt，去掉 padding/图标/+N 后文案约 128-170pt）
- 多 Agent 时每 2s 自动轮播，轮完一圈后自动收回（2026-12-07，见下方决策）

**2026-12-07 决策：已改为自动轮播**（替代 2026-12-03 的「先手动观察」）。实现位于 `NotchView`，不改 Resolver / Coordinator API：

- 新增 `peekRotationTimer`（`Timer.publish(every: 2.0, on: .main, in: .common)`），与 header `carouselTimer` 同节奏，由 `.onReceive` 驱动 `advanceLiveAgentPeek()`。
- 前置条件：`isLiveAgentPeek && viewModel.status == .closed` 且 `PeekStatusResolver.activeSessions(in:).count > 1`；**单活跃会话不轮播**，保持原 3s 自动收回。
- 每个 tick 调 `PeekStatusResolver.next(in:cursor:)`：有下一个 → `showLiveAgentPeek`（重置 3s 兜底计时，每个会话净显示 2s）；队尾返回 nil → `hideLiveAgentPeek()` 关闭。
- 不回绕，与手动 ⌃⌘K 语义一致（§4.5）；两者共用 `livePeekCursor`，手动切换会改变后续自动轮播的起点。
- 说明：3s `duration` 仍作为兜底保留，正常情况下 2s 轮播先触发。

**不新增 `peerProviders` / `Target.icons`**：header 的 2 图标重叠栈只属于 header（NotchView.swift:799-815），peek 不复用；「+N」的计数由视图用同一活跃谓词对 `instances` 计数即可。

### 4.3 生命周期

| 触发 | 类型 | 停留 | 说明 |
|---|---|---|---|
| ⌃⌘K 唤出（有活跃 Agent） | agent live | 单 Agent：**3s 自动收回**；多 Agent：每 2s 轮播一个，轮完自动收回（2026-12-07） | 用 `duration: 3.0, persistent: false`，3s 仅作兜底；轮播每次重置该计时 |
| 多 Agent 自动轮播（2s tick） | — | 逐个显示，队尾关闭并清 cursor | 仅 `isLiveAgentPeek && 面板关闭 && activeSessions.count > 1` 时生效 |
| ⌃⌘K 再次按下（live 可见） | — | `next(...)` 切到下一个；**在最后一个之后再按 = 关闭并清 cursor** | 1 个 Agent 时按 2 次关闭，与现状一致 |
| 全部会话离开活跃集合 | — | 立即隐藏 + 清 cursor | |
| 切歌且音乐卡片被隐藏 | music | 按其 `duration`（3s） | 沿用现状 |
| Agent 完成且音乐卡片可见 | agent 完成 | 按其 `duration`（3s） | 沿用现状（`"<Provider> finished"`） |
| 非 live peek 显示中按 ⌃⌘K | — | 关闭 | 沿用现状 |

**review D4：live 可见时抑制临时 peek**。`showPeek` 是整结构替换（Coordinator:144-154），若不抑制，切歌（`handleTrackChange`，1535，条件 `isAnyProcessing && !showMusicActivity`）或 vibe 模式下的完成提示（1524）会把 live peek 顶掉。规则：

- 在 `handleTrackChange`、`showAgentCompletionPeek`、`handleTogglePeek` 的 music 分支入口统一加 `guard !isLiveAgentPeek`。
- 定义（review D2，不新增字段；2026-12-03 起用 cursor 判定，因为 live peek 不再 persistent）：

```swift
private var isLiveAgentPeek: Bool {
    let peek = activityCoordinator.peekNotification
    return peek.show && peek.type == .agentStatus && livePeekCursor != nil
}
```

- 自动收回（2026-12-03）：`schedulePeekHide()` 计时结束时 `didSet` 触发 `handlePeekNotificationChange`，在 `show == false` 分支清 `livePeekCursor`，下次 ⌃⌘K 从队首重新开始。
- 临时 peek 结束时**不重放** live peek（保持简单；用户可再按 ⌃⌘K 唤出）。

**刷新**：live 可见期间，扩展已有的 `.onChange(of: sessionMonitor.instances)`（NotchView.swift:265-268，不是新挂一个）：

- `current(in:cursor:)` 为空 → `hidePeek()` + 清 cursor
- 否则**仅当** `message / provider` 与当前 peek 不同才 `updateLiveAgentPeek`（review D7/2：`PeekNotification` 没有 sessionId/activeCount 字段，不能拿它们比较；instances 每次 `lastActivity` 变化都会发布，避免高频空写引发文字动画）
- `updateLiveAgentPeek` 只用于 `.agentStatus` peek：`peekNotification` 的 `didSet` 会走 `schedulePeekHide()`，即每次文案真正变化时把 3s 计时重新起算（值未变则不写，不会无限续期）

**面板打开**：`peekNotificationView` 的 guard 是 `viewModel.status == .closed`（736），但 show 状态会残留。`onChange(of: viewModel.status)` 进入 `.opened` 时 → `hidePeek()` + 清 cursor（补丁，现状无此逻辑）。

**vibe 模式边界（review D8）**：`usesClosedVibeMode = vibeGlowEnabled && status != .opened && isAnyProcessing`（556-557），此时音乐卡片与活跃 Agent 同时存在。

**2026-12-09 调整：播放中的音乐优先**（用户实测反馈）

- 现象：音乐播放 + Agent 运行时按 ⌃⌘K，弹出的是 Agent live peek，而此刻被盖住的恰恰是音乐。
- 规则改为：**播放中的音乐优先 → 活跃 Agent（轮播）→ fallback `Agent ready`**。没有音乐播放时才走 Agent 轮播。
- 判定用 `musicManager.isVisible && playbackState.isPlaying`（暂停中的曲目不算「正在播放」）。
- Agent live peek 与其轮播保持原逻辑，仅在无音乐播放时可达。

### 4.4 接口变更

**`PeekNotification` 不需要新增字段**（review M1/M2/M4）：live 判定用 `type == .agentStatus && livePeekCursor != nil`，`+N` 由视图计算。

`NotchActivityCoordinator` 新增/调整：

```swift
/// 用于 live agent peek：就地更新文案与 provider，不重放出现动画。
/// 注意：写入 peekNotification 会触发 didSet → schedulePeekHide()，
/// 内部用标志跳过，保持原有 3s 截止时间不被刷新延后。
func updateLiveAgentPeek(message: String, provider: SessionProvider?)
```

`showPeek` 保持现状；live 唤出用现有 `showPeek(type: .agentStatus, message:, icon:"cpu", duration: 3, persistent: false, provider:)`，不新增专用方法（减少 API 面）。

### 4.5 ⌃⌘K 行为

`handleTogglePeek()`：

1. `isLiveAgentPeek` → 取 `next(in:cursor:)`；有值 → `showPeek(type: .agentStatus, message: liveLabel(target), icon: "cpu", duration: 3, persistent: false, provider: target.provider)` 并 **cursor = 新目标 sessionId**；无值 → `hidePeek()` + 清 cursor
2. 非 live peek 显示中 → `hidePeek()`（现状）
3. 未显示 → **正在播放音乐**（`isVisible && isPlaying`）→ `showMusicPeek()`；否则 `current(in:cursor: nil)` 有值 → 唤出 live peek 并 **cursor = 目标 sessionId**（review D2：首次必须落 cursor，否则永远轮换不起来）；否则 fallback `showAgentStatusPeek()`（现状文案 `Agent ready`，2s）

> `handleTogglePeek` 的 1/2/3 分支互斥，music / fallback 分支**不需要**再加 `isLiveAgentPeek` guard（review-2 的冗余项）；抑制 guard 只加在 `handleTrackChange` 与 `showAgentCompletionPeek`。

### 4.6 视觉补充（已落地）

**完成 peek（方案 A）**

- `showAgentCompletionPeek(for:session:)` 直接调 `showPeek(type: .agentStatus, message: <会话标识>, icon: "checkmark.circle.fill", duration: 3, provider:)`
  - 文案不再重复 provider 名（左侧 `AgentIcon` 已表明是哪个 Agent），改为会话标识：`conversationInfo.summary` → `firstUserMessage` → `projectName` → `"Finished"`（review-3 后按用户要求补入；2026-12-07 与 live 对齐并拒绝空串 / `/`）
  - 两个调用点都传会话：`newlyCompletedSessions`（有完整 `SessionState`）与 `handleCompletionNotification`（按 `notification.sessionId` 从 `sessionMonitor.instances` 查，查不到传 nil → `"Finished"`）
- `peekStatusRow`：左 `AgentIcon` → 中间文案 → `Spacer(minLength: 4)` → 右侧绿色 `checkmark.circle.fill`（`TerminalColors.green`，与闭态 ready 指示同色）
- 判定不新增字段：`peek.provider != nil && peek.icon == "checkmark.circle.fill"`；无 provider 的 fallback（`Agent ready`）仍把 icon 画在左侧，不受影响
- 陷阱（review-3）：`showPeek` 的 `icon` 默认值就是 `checkmark.circle.fill`，live peek 必须显式传 `"cpu"`，否则会被误判为完成态而多画一个绿勾

**音乐 peek（Agent 占用 header 时）**

不再复用 `CompactMusicActivityView`（title/artist 两行在 26pt 行高内拥挤），改为 `peekMusicRow`：

- 18pt 封面（无封面 → `music.note`）+ 单行 `Title  Artist`
- title `.truncationMode(.tail)`，artist `layoutPriority(1)`——预期效果是歌名先截断、歌手保宽度；**SwiftUI HStack 的实际压缩顺序需实机确认**（review-3：不能写成绝对断言）
- 右侧 `CompactAudioSpectrumView` 16×12，渐变与普通音乐卡一致
- horizontal padding 7，与封面左缘 / 频谱右缘对齐

## 5. 验收标准

**单测**（`NookTests/PeekStatusResolverTests.swift`）

1. `describe`：`Waiting for approval`（用 `isWaitingForApproval` / `isWaitingForTerminalApproval` 两态各测一次）、`Compacting…`、`Thinking…`；**不测** waitingForInput/idle（不可达）。
2. tool 映射：Bash→`Running command`、Edit→`Editing file`、未知 tool→`Running <name>`（name 截断 12）；多个 inProgress 取 `startTime` 最新。
3. `activeSessions`：包含 processing / compacting / 两个 approval 态；排除 waitingForInput/idle；**approval 置顶**；组内 `lastActivity` 倒序 + 稳定 tie-break；不依赖输入顺序。
4. `current(in:cursor:)`：空→nil；cursor 在→该会话；cursor 失效→第一个。
5. `next(in:cursor:)`：单元素→**nil**；cursor 在→下一个；**队尾→nil**；cursor nil/失效→第一个。
6. 可见性：`PeekStatusResolver` / `Target` 为 internal（测试编译即证）。

**手动验证**

1. 单 Agent 在跑：⌃⌘K → 显示会话名（拿不到时回退 `firstUserMessage` / 目录名）；**3s 后自动收回**（2026-12-03 调整，不再常驻）。
2. 两个 Agent：首次显示最近活动者 + `+1`；**2s 后自动切到另一个，再 2s 后自动关闭**（2026-12-07）；期间按 ⌃⌘K 可提前切下一个，队尾按下则关闭；关闭后立刻再按，重新从最近活动者开始。
3. 全部 Agent 停止：live peek 立即消失。
4. live peek 可见时切歌 / 其他 Agent 完成：**不弹临时 peek**（被抑制）；被展示的 Agent 完成后自动切到仍活跃的会话，全部结束则隐藏。
5. 面板打开：peek 消失；关闭面板后不残留；cursor 已清（再按从最近活动者开始）。
6. 无活跃 Agent、音乐卡片可见时 ⌃⌘K：进度条形态（现状）。
7. Agent 跑、音乐切歌（无 live peek）：弹紧凑音乐卡 3s。
8. 音乐卡片可见、Agent 完成（无 live peek）：弹**会话标识**（`summary` → `projectName` → `Finished`）3s，左侧 Agent 图标、右侧绿勾。
9. 构建：`xcodebuild ... build` 通过。

## 6. review 结论（已结案，Q1-Q5）

| 问题 | 结论 |
|---|---|
| Q1 `lastActivity` 是否全 provider 随 tool 刷新 | 是。claude 481 / codex 725,785 / 其余 1624；无系统性偏向（claude 事件频率略高，可接受） |
| Q2 `inProgress` 可达性 | 五个 provider 全部可达，无需 provider 专属回退文案 |
| Q3 现有 hide guard 是否足够 | 足够。全仓 `isVisible = false` 仅 1114（handleProcessingChange）/ 1138（handleStatusChange）/ 1155（syncVisibilityForVibeGlow）三处且都带 peek guard；真正缺口是 D4（临时 peek 覆盖 live），已写入 §4.3 |
| Q4 question chip / 权限条与 peek 优先级 | 不需要互斥：chip 替换 header（762-777）、权限是 header 图标（860-874）、peek 是下方独立行（736），可并存，高度叠加 26pt |
| Q5 N+1 关闭是否直觉 | 保留 N+1（peek 无点击/Esc 关闭路径），实现为 `next` 在队尾返回 nil（不回绕），否则该关闭分支不可达（review-3 N1） |

## 7. 影响文件

| 文件 | 改动 |
|---|---|
| `Nook/Core/PeekStatusResolver.swift` | 新增：`describe` + `activeSessions` + `current` / `next` + `Target`（全 internal） |
| `Nook/Core/NotchActivityCoordinator.swift` | 新增 `updateLiveAgentPeek(message:provider:)`；`PeekNotification` **不改字段** |
| `Nook/UI/Views/NotchView.swift` | agent 行 `+N` 渲染；`isLiveAgentPeek` 判定与临时 peek 抑制；`peekRotationTimer` + `advanceLiveAgentPeek()`（多 Agent 2s 轮播）；扩展 265 的 `onChange(instances)`；⌃⌘K 轮换与 cursor；打开面板时清理 |
| `NookTests/PeekStatusResolverTests.swift` | 新增单测 |

## 8. 隐私权衡（刻意保留）

关闭态 peek 会在用户未主动唤出时展示会话标识（完成 peek）或 `summary → firstUserMessage → projectName`（live peek），屏幕共享/录屏场景下可能暴露会话内容。这是「peek 显示会话名」的直接代价，取舍：

- 仅 1 行文本，live / 完成 peek 均 3s 收回，暴露窗口有限
- `describe` 只输出动词粒度，不拼接工具参数、文件路径
- 日志已脱敏：opencode `sessionTitle` 只记录会话 id 与标题长度（`HookSocketServer` / `SessionStore` 两处）
- 若需要更严格策略（如「peek 只显示 provider」），应作为独立设置项，不在本 spec 范围内
