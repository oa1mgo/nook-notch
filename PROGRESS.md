# Progress · managed by `progressing` skill

> Last updated: 2026-12-23

> 一条目一行；详情在各自 spec/plan/debug 文件（见 `Detail:`）。手动编辑会破坏格式契约 —— 改完请跑格式闸门。

## Open
- [2026-12-22] 完成 peek 被音乐前置条件吞掉 — `showAgentCompletionPeek` 的 `guard showMusicActivity` 要求音乐卡片正盖住 notch，音乐不播（`musicManager.isVisible == false`）或多 agent 仍在跑（`isAnyProcessing`）时完成提示完全不出现，只剩头部对勾，且该路径无日志。根因在 NotchView:1792 + showMusicActivity:394。Done when: 音乐关闭/多 agent 场景每次完成都有 peek（或明确拍板保留现状并写进 peek spec）
- [2026-09-30] chat 历史回填决策 — 重启丢历史 + sessionStart 断档根因已确认。Done when: 用户拍板 A 不修（关闭本条）或 B 立项。Detail: docs/debug/2026-09-30-app-restart-chat-history-loss.md
- [2026-09-22] question Phase 1 e2e + pendingQuestionContext 清理 — 全链路未手测，context 在 phase 离开 .waitingForInput 时未清空。Done when: e2e 通过且 context 清空。Detail: docs/specs/2026-09-02-question-tool-notch-prompt-design.md
- [2026-09-22] permission/question 决策沉淀进 spec — Y/N/A 已进 09-23 spec；auto-expand 与 QuestionPanel NSEvent monitor 仍只在代码/commit。Done when: 07-10 与 09-02 spec 更新对应章节。Detail: docs/specs/2026-07-10-opencode-permission-handling.md
- [2026-09-22] createMinimalConfig JSON 备份 — 损坏时直接覆盖原文件。Done when: 覆盖前存在 backup 逻辑
- [2026-09-22] yabai 缺失 UX 提示 — fallback 可用但精度低且无提示。Done when: 设置页说明或失败一次性提示落地

- [2026-12-18] opencode 2.x 迁移（断链已实测）— 2.5.1 插件加载失败 + 事件词表整体重命名，Nook 零事件；契约已定（双形态单文件 + 插件层翻译 + Swift 侧 17 文件改动 §4.4，含断连态）。Done when: 2.x 真机会话/工具/权限全链路可用且 1.19 不回归。Detail: docs/specs/2026-06-17-opencode-v1.17-compatibility-matrix.md
- [2026-12-15] agent provider 分层重构（spec 定稿，未开工）— 4 层共享实现 + ProviderProfile 注册表，Phase 0→5. Done when: Phase 1（SessionLivenessPolicy）合入且全量测试绿. Detail: docs/specs/2026-12-15-agent-provider-layer-refactor.md
- [2026-11-27] opencode session-end recovery — 分支 12 commits，207 测试全绿 + 真机 log 验证 turn-end / permission.replied / 静默兜底。Done when: PR 合入 upstream/main。Detail: docs/superpowers/plans/2026-10-23-opencode-session-end-recovery.md


## Verify
- [2026-12-07] WorkBuddy hook 接入（第 7 个 provider）— `~/.workbuddy/settings.json` 顶层 hooks（Claude schema，无 matcher），bridge 注入 `origin: "workbuddy"` 区分 Claude/Cursor；7 事件适配（PostToolUseFailure → stop status=error）、ChatItem 流、teal 图标（#0FB99B）、通用 external-agent 底栏；installer 保留用户 sync-agents-skills.sh 且幂等；342 测试全绿（新增 WorkBuddyAdapterTests 14 项）。Awaiting: 真机验证 WorkBuddy hooks 实际触发（另：hooks 是否在沙箱内执行未确证）与工具流/Stop/通知/ChatView。Detail: Nook/Services/Hooks/WorkBuddyHookInstaller.swift
- [2026-12-04] Trae hook 接入 — provider/icon/installer（CN+intl、matcher 用正则 `.*`）/6 事件适配/ChatView 仅「Open Trae」；328 测试全绿（新增 TraeAdapterTests 9 项）。Awaiting: Trae Settings > Hooks 启用（默认「沙箱运行」实测可连 /tmp/nook.sock，无需切本地自动运行），真机验证工具流/Stop/通知/ChatView。Detail: Nook/Services/Hooks/TraeHookInstaller.swift
- [2026-12-03] peek agent live 状态 + 多 Agent 轮换 — commit 89ca921/c140b59/f3f4ff2，构建通过、Resolver 16 单测全绿；opencode 会话标题已采集，live peek 改 3s 自动收回、文案用会话名。Awaiting: 真机手测（单/多 Agent 轮换、标题显示、3s 收回、live 期间切歌/完成不弹、面板打开不残留）。Detail: docs/specs/2026-12-01-peek-agent-live-status.md
- [2026-12-03] Peek 多 Agent 轮换 — 89ca921/c140b59/f3f4ff2；构建和 16 项 Resolver 测试通过。已采集 OpenCode 会话标题，速览显示会话名，3s 收回。Awaiting: 真机验证单/多 Agent 轮换、标题、3s 收回、切歌/完成不打断、面板打开不残留。Detail: docs/specs/2026-12-01-peek-agent-live-status.md
- [2026-09-30] session list ⌃R 单一 pending 直达 — 已随 PR #19 上送（95 测试全绿，双 review 通过）。Awaiting: Task 5 手测 6 项
- [2026-09-24] session list Y/N/A shortcuts — N 已确认可响应。Awaiting: Esc 不关 notch、2+ pending 高亮、通知不抢焦点
- [2026-09-22] Ctrl+R 打开 question panel — session list + chat view 双路径。Awaiting: 用户手测
- [2026-09-22] permission Y/N/A + auto-expand — log 证实 asked→expand→replied 全链路。Awaiting: 用户手感/视觉确认

- [2026-12-10] agent permission 回执 / Open 动作统一 — PromptActionResolver 统一能力判定、SessionOpener 统一 terminal/desktop 降级、⌃R 唯一 owner。Awaiting: 真机四路径手测 + Antigravity 宿主链路实测。Detail: docs/specs/2026-12-09-agent-permission-reply-and-open-action.md
- [2026-12-07] WorkBuddy hook 接入（第 7 个 provider）— installer 幂等、7 事件适配（PostToolUseFailure→stop error）、ChatItem 流、teal 图标。Awaiting: 真机验证 hooks 触发与工具流/Stop/通知。Detail: Nook/Services/Hooks/WorkBuddyHookInstaller.swift
- [2026-12-04] Trae hook 接入 — provider/icon/installer（CN+intl，matcher 用正则）、6 事件适配。Awaiting: 真机验证工具流/Stop/通知/ChatView。Detail: Nook/Services/Hooks/TraeHookInstaller.swift
- [2026-12-03] peek agent live 状态 + 多 Agent 轮换 — commit 89ca921/c140b59/f3f4ff2，Resolver 16 单测全绿。Awaiting: 真机手测单/多 Agent 轮换、标题显示、3s 收回。Detail: docs/specs/2026-12-01-peek-agent-live-status.md
- [2026-12-23] PR #26 review 修复 — 插件 capabilities 可恢复（socket inode 变即重发 + send 返回投递结果）、三 installer 读失败不覆写、cwd 重建保留 capabilities/serverPort、等待态遇 failed/非 shutdown interrupted 回 idle、`.disconnected` 行可手动归档、question 能力补 formReply、6 项 Minor（SessionEnd 工具标 interrupted / ps 失败→unknown / host 查询复用 in-flight / Open 失败提示 / 问答补到 requestId 后仍自动展开）；433 测试 + 插件 685 断言全绿。Awaiting: 推送回 review + 真机确认设置页安装失败开关回弹与 Open 失败提示文案


## Paused
- question Phase 2 Claude/Codex/Cursor inline 回答 — 等 Claude Code 装机。Restart: docs/specs/2026-09-02-question-tool-notch-prompt-design.md
- #78 Bug H trailing-echo — Fix 2 已 commit 等自然复现。Restart: grep trailing-echo /tmp/nook-debug.log
- #79 Bug I subagent race — 诊断已部署未命中。Restart: grep "DIAG #79" /tmp/nook-debug.log
- customIcon type (AnyView→generic) — 2026-06-23 用户决议延后。Restart: AgentSettingsView.brandIcon(for:) 注释
- Bug J reasoning flush — 上游 bug 0 复现。Restart: docs/debug/2026-06-23-bug-j-reasoning-flush.md
- picker panel height 数据驱动根治 — 当前 16pt buffer 不触发。Restart: docs/specs/2026-07-01-picker-panel-height-redesign.md
- opencode review 待查 #6/#7/#10/#11 — SessionStore/HookSocketServer 未排查。Restart: docs/specs/2026-06-17-opencode-v1.17-compatibility-matrix.md
