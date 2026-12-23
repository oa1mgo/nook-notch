//
//  SessionState.swift
//  Nook
//
//  Unified state model for a Claude session.
//  Consolidates all state that was previously spread across multiple components.
//

import Foundation

/// Complete state for a single Claude session
/// This is the single source of truth - all state reads and writes go through SessionStore
struct SessionState: Equatable, Identifiable, Sendable {
    // MARK: - Identity

    let sessionId: String
    let provider: SessionProvider
    let cwd: String
    let projectName: String

    // MARK: - Instance Metadata

    var pid: Int?
    var tty: String?
    var isInTmux: Bool
    var serverPort: Int?

    /// Where this session actually lives (terminal vs desktop app).
    ///
    /// Precomputed by `SessionStore` off the main thread whenever `pid`
    /// changes; UI reads it directly and never runs `ps` itself. `nil` means
    /// not resolved yet (or no pid to resolve).
    var host: SessionHost?

    /// The pid `host` was resolved for, mirroring the `resolvedForPid` pattern
    /// used by provider runtime metadata. A pid change invalidates `host`.
    var hostResolvedForPid: Int?

    // MARK: - OpenCode 2.x Capabilities

    /// What the opencode instance backing this session can do, as declared by
    /// the plugin's `opencode.capabilities` event.
    ///
    /// `nil` for 1.x sessions, which need no declaration. For 2.x:
    /// - `protocolVersion` is 2 for the renamed event vocabulary.
    /// - `commandSocketOnly` means the instance exposes no HTTP server port, so
    ///   prompts must go through the command socket. It cannot be inferred from
    ///   a missing `serverPort` — a 1.x TUI may also lack one — so every
    ///   consumer (ChatView, the serverPort probe, the question reply provider)
    ///   reads this flag.
    /// - `formReply` says whether `ctx.session.form.reply` is available for
    ///   answering questions.
    var opencodeCapabilities: OpencodeCapabilities?

    /// When this session's capability was declared.
    ///
    /// Used to age out a capability whose session never materialised.
    var opencodeCapabilitiesAt: Date?

    // MARK: - State Machine

    /// Current phase in the session lifecycle.
    ///
    /// `didSet` is the single cleanup point for `promptMeta`: any transition
    /// out of a waiting phase drops the prompt. Waiting→waiting transitions do
    /// not fire it, so they must go through `enterWaiting(_:meta:)`.
    var phase: SessionPhase {
        didSet {
            if !phase.isWaiting {
                promptMeta = nil
            }
        }
    }

    /// What the current waiting prompt asks for (permission vs question) plus
    /// display details. `nil` means the waiting state carries no prompt (e.g.
    /// a plain turn completion), or that the session is not waiting.
    var promptMeta: PromptMeta?

    // MARK: - Chat History

    /// All chat items for this session (replaces ChatHistoryManager.histories)
    var chatItems: [ChatHistoryItem]

    // MARK: - Tool Tracking

    /// Unified tool tracker (replaces 6+ dictionaries in ChatHistoryManager)
    var toolTracker: ToolTracker

    // MARK: - Subagent State

    /// State for Task tools and their nested subagent tools
    var subagentState: SubagentState

    // MARK: - Conversation Info (from JSONL parsing)

    var conversationInfo: ConversationInfo

    // MARK: - Clear Reconciliation

    /// When true, the next file update should reconcile chatItems with parser state
    /// This removes pre-/clear items that no longer exist in the JSONL
    var needsClearReconciliation: Bool

    // MARK: - Pending Question

    /// Context for an AskUserQuestion tool call awaiting an answer
    var pendingQuestionContext: AskUserQuestionContext?

    // MARK: - Timestamps

    var completionNotificationAt: Date?
    var lastActivity: Date
    var createdAt: Date

    // MARK: - Identifiable

    var id: String { sessionId }

    // MARK: - Initialization

    nonisolated init(
        sessionId: String,
        provider: SessionProvider = .claude,
        cwd: String,
        projectName: String? = nil,
        pid: Int? = nil,
        tty: String? = nil,
        isInTmux: Bool = false,
        serverPort: Int? = nil,
        host: SessionHost? = nil,
        hostResolvedForPid: Int? = nil,
        opencodeCapabilities: OpencodeCapabilities? = nil,
        opencodeCapabilitiesAt: Date? = nil,
        phase: SessionPhase = .idle,
        promptMeta: PromptMeta? = nil,
        chatItems: [ChatHistoryItem] = [],
        toolTracker: ToolTracker = ToolTracker(),
        subagentState: SubagentState = SubagentState(),
        conversationInfo: ConversationInfo = ConversationInfo(
            summary: nil, lastMessage: nil, lastMessageRole: nil,
            lastToolName: nil, firstUserMessage: nil, lastUserMessageDate: nil
        ),
        needsClearReconciliation: Bool = false,
        pendingQuestionContext: AskUserQuestionContext? = nil,
        completionNotificationAt: Date? = nil,
        lastActivity: Date = Date(),
        createdAt: Date = Date()
    ) {
        self.sessionId = sessionId
        self.provider = provider
        self.cwd = cwd
        self.projectName = projectName ?? URL(fileURLWithPath: cwd).lastPathComponent
        self.pid = pid
        self.tty = tty
        self.isInTmux = isInTmux
        self.serverPort = serverPort
        self.host = host
        self.hostResolvedForPid = hostResolvedForPid
        self.opencodeCapabilities = opencodeCapabilities
        self.opencodeCapabilitiesAt = opencodeCapabilitiesAt
        self.phase = phase
        self.promptMeta = promptMeta
        self.chatItems = chatItems
        self.toolTracker = toolTracker
        self.subagentState = subagentState
        self.conversationInfo = conversationInfo
        self.needsClearReconciliation = needsClearReconciliation
        self.pendingQuestionContext = pendingQuestionContext
        self.completionNotificationAt = completionNotificationAt
        self.lastActivity = lastActivity
        self.createdAt = createdAt
    }

    // MARK: - Waiting Transitions

    /// Enter a waiting phase together with its prompt metadata.
    ///
    /// This is the only sanctioned way to enter a waiting state. `meta == nil`
    /// is an explicit kindless waiting state and also clears stale metadata on
    /// waiting→waiting transitions (e.g. approval → another approval).
    ///
    /// - Returns: `false` when the target is not a waiting phase or the
    ///   transition is rejected by `SessionPhase.canTransition`.
    @discardableResult
    nonisolated mutating func enterWaiting(_ target: SessionPhase, meta: PromptMeta?) -> Bool {
        guard target.isWaiting, phase.canTransition(to: target) else { return false }
        phase = target
        promptMeta = meta
        return true
    }

    // MARK: - Derived Properties

    /// Whether this session needs user attention
    var needsAttention: Bool {
        phase.needsAttention
    }

    /// The active permission context, if any
    var activePermission: PermissionContext? {
        switch phase {
        case .waitingForApproval(let ctx), .waitingForTerminalApproval(let ctx):
            return ctx
        default:
            return nil
        }
    }

    // MARK: - UI Convenience Properties

    /// Stable identity for SwiftUI (combines PID and sessionId for animation stability)
    var stableId: String {
        if let pid = pid {
            return "\(pid)-\(sessionId)"
        }
        return sessionId
    }

    /// Display title: summary > first user message > project name
    var displayTitle: String {
        conversationInfo.summary ?? conversationInfo.firstUserMessage ?? projectName
    }

    /// Best hint for matching window title
    var windowHint: String {
        conversationInfo.summary ?? projectName
    }

    /// Pending tool name if waiting for approval
    var pendingToolName: String? {
        activePermission?.toolName
    }

    /// Pending tool use ID
    var pendingToolId: String? {
        activePermission?.toolUseId
    }

    /// Formatted pending tool input for display
    var pendingToolInput: String? {
        activePermission?.formattedInput
    }

    /// Last message content
    var lastMessage: String? {
        conversationInfo.lastMessage
    }

    /// Last message role
    var lastMessageRole: String? {
        conversationInfo.lastMessageRole
    }

    /// Last tool name
    var lastToolName: String? {
        conversationInfo.lastToolName
    }

    /// Summary
    var summary: String? {
        conversationInfo.summary
    }

    /// First user message
    var firstUserMessage: String? {
        conversationInfo.firstUserMessage
    }

    /// Last user message date
    var lastUserMessageDate: Date? {
        conversationInfo.lastUserMessageDate
    }

    /// Token usage for this session
    var usage: UsageInfo {
        conversationInfo.usage
    }

    /// Whether the session can be interacted with
    var canInteract: Bool {
        phase.needsAttention
    }
}

/// Where a session's agent process actually lives.
///
/// Resolved from the process ancestry, not from the provider name: the same
/// provider can run in a terminal or inside its own desktop app.
enum SessionHost: Equatable, Sendable {
    /// No matching desktop-app ancestor: a tty / tmux process.
    case terminal
    /// Hosted by a desktop app (Trae, WorkBuddy, MiniMax Code, ChatGPT, …).
    case desktop(bundleURL: URL?)
    /// No pid or no detection knowledge for this provider.
    case unknown
}

/// One-shot provider completion signal for UI affordances like sound/bounce.
/// This is intentionally separate from the active session list so providers can
/// end a turn without keeping synthetic sessions visible.
struct SessionCompletionNotification: Equatable, Identifiable, Sendable {
    let id: UUID
    let sessionId: String
    let provider: SessionProvider
    let pid: Int?

    nonisolated init(session: SessionState) {
        self.id = UUID()
        self.sessionId = session.sessionId
        self.provider = session.provider
        self.pid = session.pid
    }
}

// MARK: - Tool Tracker

/// Unified tool tracking - replaces multiple dictionaries in ChatHistoryManager
struct ToolTracker: Equatable, Sendable {
    /// Tools currently in progress, keyed by tool_use_id
    var inProgress: [String: ToolInProgress]

    /// All tool IDs we've seen (for deduplication)
    var seenIds: Set<String>

    /// Last JSONL file offset for incremental parsing
    var lastSyncOffset: UInt64

    /// Last sync timestamp
    var lastSyncTime: Date?

    nonisolated init(
        inProgress: [String: ToolInProgress] = [:],
        seenIds: Set<String> = [],
        lastSyncOffset: UInt64 = 0,
        lastSyncTime: Date? = nil
    ) {
        self.inProgress = inProgress
        self.seenIds = seenIds
        self.lastSyncOffset = lastSyncOffset
        self.lastSyncTime = lastSyncTime
    }

    /// Mark a tool ID as seen, returns true if it was new
    nonisolated mutating func markSeen(_ id: String) -> Bool {
        seenIds.insert(id).inserted
    }

    /// Check if a tool ID has been seen
    nonisolated func hasSeen(_ id: String) -> Bool {
        seenIds.contains(id)
    }

    /// Start tracking a tool
    nonisolated mutating func startTool(id: String, name: String) {
        guard markSeen(id) else { return }
        inProgress[id] = ToolInProgress(
            id: id,
            name: name,
            startTime: Date(),
            phase: .running
        )
    }

    /// Complete a tool
    nonisolated mutating func completeTool(id: String, success: Bool) {
        inProgress.removeValue(forKey: id)
    }
}

/// A tool currently in progress
struct ToolInProgress: Equatable, Sendable {
    let id: String
    let name: String
    let startTime: Date
    var phase: ToolInProgressPhase
}

/// Phase of a tool in progress
enum ToolInProgressPhase: Equatable, Sendable {
    case starting
    case running
    case pendingApproval
}

// MARK: - Subagent State

/// State for Task (subagent) tools
struct SubagentState: Equatable, Sendable {
    /// Active Task tools, keyed by task tool_use_id
    var activeTasks: [String: TaskContext]

    /// Ordered stack of active task IDs (most recent last) - used for proper tool assignment
    /// When multiple Tasks run in parallel, we use insertion order rather than timestamps
    var taskStack: [String]

    /// Mapping of agentId to Task description (for AgentOutputTool display)
    var agentDescriptions: [String: String]

    nonisolated init(activeTasks: [String: TaskContext] = [:], taskStack: [String] = [], agentDescriptions: [String: String] = [:]) {
        self.activeTasks = activeTasks
        self.taskStack = taskStack
        self.agentDescriptions = agentDescriptions
    }

    /// Whether there's an active subagent
    nonisolated var hasActiveSubagent: Bool {
        !activeTasks.isEmpty
    }

    /// Start tracking a Task tool
    nonisolated mutating func startTask(taskToolId: String, description: String? = nil) {
        activeTasks[taskToolId] = TaskContext(
            taskToolId: taskToolId,
            startTime: Date(),
            agentId: nil,
            description: description,
            subagentTools: []
        )
    }

    /// Stop tracking a Task tool
    nonisolated mutating func stopTask(taskToolId: String) {
        activeTasks.removeValue(forKey: taskToolId)
    }

    /// Set the agentId for a Task (called when agent file is discovered)
    nonisolated mutating func setAgentId(_ agentId: String, for taskToolId: String) {
        activeTasks[taskToolId]?.agentId = agentId
        if let description = activeTasks[taskToolId]?.description {
            agentDescriptions[agentId] = description
        }
    }

    /// Add a subagent tool to a specific Task by ID
    nonisolated mutating func addSubagentToolToTask(_ tool: SubagentToolCall, taskId: String) {
        activeTasks[taskId]?.subagentTools.append(tool)
    }

    /// Set all subagent tools for a specific Task (used when updating from agent file)
    nonisolated mutating func setSubagentTools(_ tools: [SubagentToolCall], for taskId: String) {
        activeTasks[taskId]?.subagentTools = tools
    }

    /// Add a subagent tool to the most recent active Task.
    /// Deduplicates by tool ID — opencode may emit multiple `running` events
    /// for the same tool (e.g. `message.part.updated partStatus=running`
    /// arriving 2-3 times within ~20ms for the same callID). Without this
    /// guard, the same SubagentToolCall is appended multiple times, inflating
    /// the subagentTools count shown in the UI.
    nonisolated mutating func addSubagentTool(_ tool: SubagentToolCall) {
        // Find most recent active task (for parallel Task support)
        guard let mostRecentTaskId = activeTasks.keys.max(by: {
            (activeTasks[$0]?.startTime ?? .distantPast) < (activeTasks[$1]?.startTime ?? .distantPast)
        }) else { return }

        // Skip if this tool ID is already tracked (opencode duplicate event)
        guard !activeTasks[mostRecentTaskId]!.subagentTools.contains(where: { $0.id == tool.id }) else {
            return
        }

        activeTasks[mostRecentTaskId]?.subagentTools.append(tool)
    }

    /// Update the status of a subagent tool across all active Tasks
    nonisolated mutating func updateSubagentToolStatus(toolId: String, status: ToolStatus) {
        for taskId in activeTasks.keys {
            if let index = activeTasks[taskId]?.subagentTools.firstIndex(where: { $0.id == toolId }) {
                activeTasks[taskId]?.subagentTools[index].status = status
                return
            }
        }
    }
}

/// Context for an active Task tool
struct TaskContext: Equatable, Sendable {
    let taskToolId: String
    let startTime: Date
    var agentId: String?
    var description: String?
    var subagentTools: [SubagentToolCall]
}
