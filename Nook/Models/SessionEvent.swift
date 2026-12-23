//
//  SessionEvent.swift
//  Nook
//
//  Unified event types for the session state machine.
//  All state changes flow through SessionStore.process(event).
//

import Foundation

/// How an OpenCode turn ended.
///
/// The 1.x event surface only had a plain "stopped" signal, which cannot
/// express a failure or an interruption — both of which must suppress the
/// completion notification so a failed run is never announced as done.
enum OpencodeTurnOutcome: Sendable, Equatable, CustomStringConvertible {
    /// The turn finished normally.
    case completed
    /// The turn failed. `error` carries opencode's error payload.
    case failed(OpencodeExecutionError)
    /// The turn was interrupted. `reason` is one of
    /// "user" / "shutdown" / "superseded" / "inactivity".
    case interrupted(reason: String)

    var description: String {
        switch self {
        case .completed:
            return "completed"
        case .failed(let error):
            return "failed(\(error.type): \(error.message))"
        case .interrupted(let reason):
            return "interrupted(\(reason))"
        }
    }
}

/// All events that can affect session state
/// This is the single entry point for state mutations
enum SessionEvent: Sendable {
    // MARK: - Hook Events (from HookSocketServer)

    /// A hook event was received from Claude Code
    case hookReceived(HookEvent)

    /// The Claude permission socket for `toolUseId` became available (true)
    /// or was closed/replied/failed (false).
    ///
    /// This is a connection-layer fact, not session state: it only tells the
    /// UI to re-evaluate `canReplyPermission` instead of trusting a stale
    /// snapshot. Never mutates the phase.
    case answerRouteChanged(sessionId: String, toolUseId: String, available: Bool)

    /// A Codex hook-backed session was created or resumed
    case codexSessionStarted(sessionId: String, cwd: String, source: String?)

    /// Codex submitted a user prompt for the current turn
    case codexPromptSubmitted(sessionId: String, cwd: String, prompt: String?)

    /// Codex began running a Bash tool
    case codexBashStarted(sessionId: String, cwd: String, toolName: String, toolUseId: String?, command: String?)

    /// Codex finished running a Bash tool
    case codexBashFinished(sessionId: String, cwd: String, toolName: String, toolUseId: String?, command: String?, output: String?, isError: Bool)

    /// Codex began running any tool (Bash, apply_patch, MCP, etc.)
    case codexToolStarted(sessionId: String, cwd: String, toolName: String, toolUseId: String?, input: [String: String], inputSummary: String?)

    /// Codex finished running any tool.
    case codexToolFinished(sessionId: String, cwd: String, toolName: String, toolUseId: String?, inputSummary: String?, output: String?, isError: Bool)

    /// Codex is waiting on a terminal-side approval prompt. Nook cannot answer
    /// Codex hook prompts over the current fire-and-forget socket path.
    case codexPermissionRequested(sessionId: String, cwd: String, toolName: String?, toolUseId: String?, input: [String: String], inputSummary: String?)

    /// Codex started or finished compacting context.
    case codexCompactingStarted(sessionId: String, cwd: String)
    case codexCompactingFinished(sessionId: String, cwd: String)

    /// Codex subagent lifecycle signals.
    case codexSubagentStarted(sessionId: String, cwd: String)
    case codexSubagentStopped(sessionId: String, cwd: String)

    /// Codex stopped the current turn
    case codexStopped(sessionId: String, cwd: String)

    /// An OpenCode session was created or resumed.
    /// `provisional` marks a plugin session.list() storage guess (see
    /// OpencodeSessionEvent.sessionStart); `pid` is the plugin-injected
    /// opencode instance pid used to match provisional cleanup.
    case opencodeSessionStarted(sessionId: String, cwd: String, provisional: Bool = false, pid: Int? = nil)

    /// OpenCode reported the session's display title (auto-generated name,
    /// updated after the first turn). Stored as `conversationInfo.summary` so
    /// the peek and session list show the real name instead of the directory.
    case opencodeSessionTitle(sessionId: String, title: String)

    /// OpenCode session entered a working state (thinking or running a tool)
    case opencodeProcessingStarted(sessionId: String, cwd: String)

    /// OpenCode is showing an interactive prompt (ask_user_question) and
    /// waiting for the user to pick an option before the model can continue.
    /// `requestId` (format `que_xxx`) is required to reply via the plugin
    /// command socket; `questions` carries the renderable options.
    case opencodeWaitingForUserInput(sessionId: String, cwd: String, toolUseId: String, questions: [QuestionItem], requestId: String?)

    /// OpenCode stopped the current turn
    case opencodeStopped(sessionId: String, cwd: String)

    /// OpenCode reported what the instance can do.
    ///
    /// `commandSocketOnly` means the instance exposes no HTTP server port, so
    /// prompts must go through the command socket. It cannot be inferred from
    /// a missing serverPort — a 1.x TUI may also lack one. `formReply` says
    /// whether `ctx.session.form.reply` is available for answering questions.
    ///
    /// The plugin sends this before the first compatible event of a session,
    /// so it may arrive before the session is registered.
    case opencodeCapabilitiesReceived(sessionId: String, cwd: String, pid: Int?, protocolVersion: Int, commandSocketOnly: Bool, formReply: Bool)

    /// An OpenCode turn ended with a failure.
    ///
    /// `outcome` distinguishes a normal completion from a failure and from an
    /// interruption: a failed or interrupted turn must NOT produce a
    /// completion notification.
    case opencodeStoppedWithOutcome(sessionId: String, cwd: String, outcome: OpencodeTurnOutcome)

    /// The OpenCode session was genuinely deleted. Under decision B this is the
    /// only removal source — `location.shutdown` marks the session
    /// disconnected instead of removing it.
    case opencodeSessionRemoved(sessionId: String, cwd: String, reason: String)


    /// OpenCode is asking for user permission to run a tool. Unlike Claude/Codex
    /// where approval is sent back through the hook socket, OpenCode requires a
    /// reply via the plugin's command socket using the `requestId` carried here.
    case opencodePermissionRequested(sessionId: String, cwd: String, permission: String, requestId: String, toolUseId: String?, input: [String: String], inputSummary: String?, alwaysPatterns: [String])

    /// OpenCode resolved a permission request outside Nook (TUI, another
    /// client, or `opencode run`'s auto-reply). `reply` is opencode's
    /// "once" / "always" / "reject".
    case opencodePermissionReplied(sessionId: String, requestId: String, reply: String)

    /// OpenCode server port received from plugin. Used for HTTP API communication.
    /// `version` is the running plugin version reported by OpenCode, used to detect
    /// stale plugin loads.
    case opencodeServerPortReceived(sessionId: String, port: Int, version: String?, pid: Int?)

    /// Cursor composer conversation was created or resumed
    case cursorSessionStarted(sessionId: String, cwd: String)

    /// Cursor entered a working state (prompt submitted, tool/result/thought/response event)
    case cursorProcessingStarted(sessionId: String, cwd: String)

    /// Cursor started compacting context.
    case cursorCompactingStarted(sessionId: String, cwd: String)

    /// Cursor stopped the current agent loop.
    case cursorStopped(sessionId: String, cwd: String, status: String?)

    /// Cursor composer conversation ended.
    case cursorSessionEnded(sessionId: String)

    /// Antigravity conversation session started.
    case antigravitySessionStarted(sessionId: String, cwd: String, pid: Int?)

    /// Antigravity entered a working state (invocation or tool execution).
    case antigravityProcessingStarted(sessionId: String, cwd: String, pid: Int?)

    /// Antigravity is waiting for user input (ask_question tool).
    case antigravityWaitingForInput(sessionId: String, cwd: String, meta: PromptMeta, pid: Int?)

    /// Antigravity stopped the current agent execution loop.
    case antigravityStopped(sessionId: String, cwd: String, terminationReason: String?, error: String?, pid: Int?)

    /// Trae conversation session started.
    case traeSessionStarted(sessionId: String, cwd: String)

    /// Trae entered a working state (prompt submitted or tool executed).
    case traeProcessingStarted(sessionId: String, cwd: String)

    /// Trae is waiting for the user to confirm something.
    case traeWaitingForInput(sessionId: String, cwd: String, meta: PromptMeta)

    /// Trae stopped the current turn.
    case traeStopped(sessionId: String, cwd: String, status: String?)

    /// WorkBuddy conversation session started.
    case workbuddySessionStarted(sessionId: String, cwd: String)

    /// WorkBuddy entered a working state (prompt submitted or tool executed).
    case workbuddyProcessingStarted(sessionId: String, cwd: String)

    /// WorkBuddy is waiting for the user to confirm something.
    case workbuddyWaitingForInput(sessionId: String, cwd: String, meta: PromptMeta)

    /// WorkBuddy stopped the current turn.
    case workbuddyStopped(sessionId: String, cwd: String, status: String?)

    /// MiniMax Code conversation session started.
    case minimaxSessionStarted(sessionId: String, cwd: String)

    /// MiniMax Code entered a working state (prompt submitted or tool executed).
    case minimaxProcessingStarted(sessionId: String, cwd: String)

    /// MiniMax Code is waiting for the user to confirm something.
    case minimaxWaitingForInput(sessionId: String, cwd: String, meta: PromptMeta)

    /// MiniMax Code stopped the current turn (or the session ended).
    case minimaxStopped(sessionId: String, cwd: String, status: String?)

    // MARK: - Unified ChatItem Updates (from provider adapters)

    /// A provider adapter produced a chat item operation (insert/update/remove).
    /// This is the unified entry point that replaces provider-specific cases
    /// for chat item mutations.
    case chatItemUpdate(ChatItemUpdate)

    /// A provider adapter produced multiple chat item operations in a batch.
    case chatItemBatch([ChatItemUpdate])

    /// A provider adapter produced live-stream chat item operations that
    /// should also drive lifecycle effects such as phase/tool tracking.
    case realtimeChatItemBatch([ChatItemUpdate])

    // MARK: - OpenCode Fallback Events

    /// OpenCode's `message.part.updated(type=text)` event for user
    /// messages never arrives at Nook (socket transport drops it).
    /// This event is emitted locally from ChatView as a fallback so
    /// the user's prompt appears in the chat immediately.
    case opencodePromptSubmitted(sessionId: String, cwd: String, prompt: String)

    // MARK: - Permission Events (user actions)

    /// User approved a permission request
    case permissionApproved(sessionId: String, toolUseId: String)

    /// User denied a permission request
    case permissionDenied(sessionId: String, toolUseId: String, reason: String?)

    /// Permission socket failed (connection died before response)
    case permissionSocketFailed(sessionId: String, toolUseId: String)

    // MARK: - Tool Completion Events (from JSONL parsing)

    /// A tool was detected as completed via JSONL result
    /// This is the authoritative signal that a tool has finished
    case toolCompleted(sessionId: String, toolUseId: String, result: ToolCompletionResult)

    // MARK: - Interrupt Events (from JSONLInterruptWatcher)

    /// User interrupted Claude (detected via JSONL)
    case interruptDetected(sessionId: String)

    // MARK: - Subagent Events (Task tool tracking)

    /// A Task (subagent) tool has started
    case subagentStarted(sessionId: String, taskToolId: String)

    /// A tool was executed within an active subagent
    case subagentToolExecuted(sessionId: String, tool: SubagentToolCall)

    /// A subagent tool completed (status update)
    case subagentToolCompleted(sessionId: String, toolId: String, status: ToolStatus)

    /// A Task (subagent) tool has stopped
    case subagentStopped(sessionId: String, taskToolId: String)

    /// Agent file was updated with new subagent tools (from AgentFileWatcher)
    case agentFileUpdated(sessionId: String, taskToolId: String, tools: [SubagentToolInfo])

    // MARK: - Clear Events (from JSONL detection)

    /// User issued /clear command - reset UI state while keeping session alive
    case clearDetected(sessionId: String)

    // MARK: - Session Lifecycle

    /// Session has ended
    case sessionEnded(sessionId: String)

    /// Request to load initial history from file
    case loadHistory(sessionId: String, cwd: String)

    /// Request a full Claude file sync through the Store's lifetime-checked reader.
    case syncHistory(sessionId: String, cwd: String)
}

/// Parsed content passed to the Claude adapter; never an unversioned Store event.
struct FileUpdatePayload: Sendable {
    let sessionId: String
    let cwd: String
    /// Messages to process - either only new messages (if isIncremental) or all messages
    let messages: [ChatMessage]
    /// When true, messages contains only NEW messages since last update
    /// When false, messages contains ALL messages (used for initial load or after /clear)
    let isIncremental: Bool
    let completedToolIds: Set<String>
    let toolResults: [String: ConversationParser.ToolResult]
    let structuredResults: [String: ToolResultData]
}

/// Result of a tool completion detected from JSONL
struct ToolCompletionResult: Sendable {
    let status: ToolStatus
    let result: String?
    let structuredResult: ToolResultData?

    nonisolated static func from(parserResult: ConversationParser.ToolResult?, structuredResult: ToolResultData?) -> ToolCompletionResult {
        let status: ToolStatus
        if parserResult?.isInterrupted == true {
            status = .interrupted
        } else if parserResult?.isError == true {
            status = .error
        } else {
            status = .success
        }

        var resultText: String? = nil
        if let r = parserResult {
            if !r.isInterrupted {
                if let stdout = r.stdout, !stdout.isEmpty {
                    resultText = stdout
                } else if let stderr = r.stderr, !stderr.isEmpty {
                    resultText = stderr
                } else if let content = r.content, !content.isEmpty {
                    resultText = content
                }
            }
        }

        return ToolCompletionResult(status: status, result: resultText, structuredResult: structuredResult)
    }
}

// MARK: - Hook Event Extensions

extension HookEvent {
    /// Determine the target session phase based on this hook event
    nonisolated func determinePhase() -> SessionPhase {
        // PreCompact takes priority
        if event == "PreCompact" {
            return .compacting
        }

        // Permission request creates waitingForApproval state
        if expectsResponse, let tool = tool {
            // AskUserQuestion is user input (not approval), so use
            // .waitingForInput for consistent cross-provider behavior.
            // Claude sends status: "waiting_for_input"; OpenCode sends
            // PermissionRequest — both should render the same way.
            if ToolKind.classify(tool) == .askUserQuestion {
                return .waitingForInput
            }
            return .waitingForApproval(PermissionContext(
                toolUseId: toolUseId ?? "",
                toolName: tool,
                toolInput: toolInput,
                receivedAt: Date()
            ))
        }

        switch status {
        case "waiting_for_input":
            return .waitingForInput
        case "running_tool", "processing", "starting":
            return .processing
        case "compacting":
            return .compacting
        case "ended":
            return .ended
        default:
            return .idle
        }
    }

    /// What the current event is waiting on, if anything.
    ///
    /// Must be derived from the event payload rather than the resulting phase:
    /// `waitingForInput` covers both real questions (Claude `AskUserQuestion`)
    /// and kindless turn boundaries (`ExitPlanMode`), and provider lifecycle
    /// events reuse it for display-only permission prompts.
    nonisolated var promptMeta: PromptMeta? {
        if expectsResponse, let tool {
            let kind: PromptKind = ToolKind.classify(tool) == .askUserQuestion ? .question : .permission
            return PromptMeta(kind: kind, toolName: tool)
        }

        // Claude surfaces `AskUserQuestion` through PreToolUse as
        // `status: waiting_for_input`; every other waiting_for_input event
        // (e.g. ExitPlanMode) is a plain waiting state with no prompt.
        if status == "waiting_for_input",
           let tool,
           ToolKind.classify(tool) == .askUserQuestion {
            return PromptMeta(kind: .question, toolName: tool)
        }

        return nil
    }

    /// Whether this is a tool-related event
    nonisolated var isToolEvent: Bool {
        event == "PreToolUse" || event == "PostToolUse" || event == "PermissionRequest"
    }

    /// Whether this event should trigger a file sync
    nonisolated var shouldSyncFile: Bool {
        switch event {
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop":
            return true
        default:
            return false
        }
    }
}

// MARK: - Debug Description

extension SessionEvent: CustomStringConvertible {
    nonisolated var description: String {
        switch self {
        case .hookReceived(let event):
            return "hookReceived(\(event.event), session: \(event.sessionId.prefix(8)))"
        case .answerRouteChanged(let sessionId, let toolUseId, let available):
            return "answerRouteChanged(session: \(sessionId.prefix(8)), tool: \(toolUseId.prefix(12)), available: \(available))"
        case .codexSessionStarted(let sessionId, _, _):
            return "codexSessionStarted(session: \(sessionId.prefix(8)))"
        case .codexPromptSubmitted(let sessionId, _, _):
            return "codexPromptSubmitted(session: \(sessionId.prefix(8)))"
        case .codexBashStarted(let sessionId, _, let toolName, _, _):
            return "codexBashStarted(session: \(sessionId.prefix(8)), tool: \(toolName))"
        case .codexBashFinished(let sessionId, _, let toolName, _, _, _, _):
            return "codexBashFinished(session: \(sessionId.prefix(8)), tool: \(toolName))"
        case .codexToolStarted(let sessionId, _, let toolName, _, _, _):
            return "codexToolStarted(session: \(sessionId.prefix(8)), tool: \(toolName))"
        case .codexToolFinished(let sessionId, _, let toolName, _, _, _, _):
            return "codexToolFinished(session: \(sessionId.prefix(8)), tool: \(toolName))"
        case .codexPermissionRequested(let sessionId, _, let toolName, _, _, _):
            return "codexPermissionRequested(session: \(sessionId.prefix(8)), tool: \(toolName ?? "nil"))"
        case .codexCompactingStarted(let sessionId, _):
            return "codexCompactingStarted(session: \(sessionId.prefix(8)))"
        case .codexCompactingFinished(let sessionId, _):
            return "codexCompactingFinished(session: \(sessionId.prefix(8)))"
        case .codexSubagentStarted(let sessionId, _):
            return "codexSubagentStarted(session: \(sessionId.prefix(8)))"
        case .codexSubagentStopped(let sessionId, _):
            return "codexSubagentStopped(session: \(sessionId.prefix(8)))"
        case .codexStopped(let sessionId, _):
            return "codexStopped(session: \(sessionId.prefix(8)))"
        case .opencodeSessionStarted(let sessionId, _, _, _):
            return "opencodeSessionStarted(session: \(sessionId.prefix(8)))"
        case .opencodeSessionTitle(let sessionId, let title):
            return "opencodeSessionTitle(session: \(sessionId.prefix(8)), title: \(title.prefix(24)))"
        case .opencodeProcessingStarted(let sessionId, _):
            return "opencodeProcessingStarted(session: \(sessionId.prefix(8)))"
        case .opencodeWaitingForUserInput(let sessionId, _, _, _, _):
            return "opencodeWaitingForUserInput(session: \(sessionId.prefix(8)))"
        case .opencodeStopped(let sessionId, _):
            return "opencodeStopped(session: \(sessionId.prefix(8)))"
        case .opencodeCapabilitiesReceived(let sessionId, _, _, let protocolVersion, let commandSocketOnly, let formReply):
            return "opencodeCapabilitiesReceived(session: \(sessionId.prefix(8)), protocol: \(protocolVersion), commandSocketOnly: \(commandSocketOnly), formReply: \(formReply))"
        case .opencodeStoppedWithOutcome(let sessionId, _, let outcome):
            return "opencodeStoppedWithOutcome(session: \(sessionId.prefix(8)), outcome: \(outcome))"
        case .opencodeSessionRemoved(let sessionId, _, let reason):
            return "opencodeSessionRemoved(session: \(sessionId.prefix(8)), reason: \(reason))"
        case .opencodePermissionRequested(let sessionId, _, let permission, let requestId, _, _, _, _):
            return "opencodePermissionRequested(session: \(sessionId.prefix(8)), permission: \(permission), requestId: \(requestId.prefix(12)))"
        case .opencodePermissionReplied(let sessionId, let requestId, let reply):
            return "opencodePermissionReplied(session: \(sessionId.prefix(8)), requestId: \(requestId.prefix(12)), reply: \(reply))"
        case .opencodeServerPortReceived(let sessionId, let port, let version, let pid):
            return "opencodeServerPortReceived(session: \(sessionId.prefix(8)), port: \(port), pid: \(pid ?? -1), version: \(version ?? "-"))"
        case .cursorSessionStarted(let sessionId, _):
            return "cursorSessionStarted(session: \(sessionId.prefix(8)))"
        case .cursorProcessingStarted(let sessionId, _):
            return "cursorProcessingStarted(session: \(sessionId.prefix(8)))"
        case .cursorCompactingStarted(let sessionId, _):
            return "cursorCompactingStarted(session: \(sessionId.prefix(8)))"
        case .cursorStopped(let sessionId, _, let status):
            return "cursorStopped(session: \(sessionId.prefix(8)), status: \(status ?? "nil"))"
        case .cursorSessionEnded(let sessionId):
            return "cursorSessionEnded(session: \(sessionId.prefix(8)))"
        case .antigravitySessionStarted(let sessionId, _, _):
            return "antigravitySessionStarted(session: \(sessionId.prefix(8)))"
        case .antigravityProcessingStarted(let sessionId, _, _):
            return "antigravityProcessingStarted(session: \(sessionId.prefix(8)))"
        case .antigravityWaitingForInput(let sessionId, _, _, _):
            return "antigravityWaitingForInput(session: \(sessionId.prefix(8)))"
        case .antigravityStopped(let sessionId, _, let terminationReason, _, _):
            return "antigravityStopped(session: \(sessionId.prefix(8)), reason: \(terminationReason ?? "nil"))"
        case .traeSessionStarted(let sessionId, _):
            return "traeSessionStarted(session: \(sessionId.prefix(8)))"
        case .traeProcessingStarted(let sessionId, _):
            return "traeProcessingStarted(session: \(sessionId.prefix(8)))"
        case .traeWaitingForInput(let sessionId, _, _):
            return "traeWaitingForInput(session: \(sessionId.prefix(8)))"
        case .traeStopped(let sessionId, _, let status):
            return "traeStopped(session: \(sessionId.prefix(8)), status: \(status ?? "nil"))"
        case .workbuddySessionStarted(let sessionId, _):
            return "workbuddySessionStarted(session: \(sessionId.prefix(8)))"
        case .workbuddyProcessingStarted(let sessionId, _):
            return "workbuddyProcessingStarted(session: \(sessionId.prefix(8)))"
        case .workbuddyWaitingForInput(let sessionId, _, _):
            return "workbuddyWaitingForInput(session: \(sessionId.prefix(8)))"
        case .workbuddyStopped(let sessionId, _, let status):
            return "workbuddyStopped(session: \(sessionId.prefix(8)), status: \(status ?? "nil"))"
        case .minimaxSessionStarted(let sessionId, _):
            return "minimaxSessionStarted(session: \(sessionId.prefix(8)))"
        case .minimaxProcessingStarted(let sessionId, _):
            return "minimaxProcessingStarted(session: \(sessionId.prefix(8)))"
        case .minimaxWaitingForInput(let sessionId, _, _):
            return "minimaxWaitingForInput(session: \(sessionId.prefix(8)))"
        case .minimaxStopped(let sessionId, _, let status):
            return "minimaxStopped(session: \(sessionId.prefix(8)), status: \(status ?? "nil"))"
        case .permissionApproved(let sessionId, let toolUseId):
            return "permissionApproved(session: \(sessionId.prefix(8)), tool: \(toolUseId.prefix(12)))"
        case .permissionDenied(let sessionId, let toolUseId, _):
            return "permissionDenied(session: \(sessionId.prefix(8)), tool: \(toolUseId.prefix(12)))"
        case .permissionSocketFailed(let sessionId, let toolUseId):
            return "permissionSocketFailed(session: \(sessionId.prefix(8)), tool: \(toolUseId.prefix(12)))"
        case .interruptDetected(let sessionId):
            return "interruptDetected(session: \(sessionId.prefix(8)))"
        case .clearDetected(let sessionId):
            return "clearDetected(session: \(sessionId.prefix(8)))"
        case .sessionEnded(let sessionId):
            return "sessionEnded(session: \(sessionId.prefix(8)))"
        case .loadHistory(let sessionId, _):
            return "loadHistory(session: \(sessionId.prefix(8)))"
        case .syncHistory(let sessionId, _):
            return "syncHistory(session: \(sessionId.prefix(8)))"
        case .toolCompleted(let sessionId, let toolUseId, let result):
            return "toolCompleted(session: \(sessionId.prefix(8)), tool: \(toolUseId.prefix(12)), status: \(result.status))"
        case .subagentStarted(let sessionId, let taskToolId):
            return "subagentStarted(session: \(sessionId.prefix(8)), task: \(taskToolId.prefix(12)))"
        case .subagentToolExecuted(let sessionId, let tool):
            return "subagentToolExecuted(session: \(sessionId.prefix(8)), tool: \(tool.name))"
        case .subagentToolCompleted(let sessionId, let toolId, let status):
            return "subagentToolCompleted(session: \(sessionId.prefix(8)), tool: \(toolId.prefix(12)), status: \(status))"
        case .subagentStopped(let sessionId, let taskToolId):
            return "subagentStopped(session: \(sessionId.prefix(8)), task: \(taskToolId.prefix(12)))"
        case .agentFileUpdated(let sessionId, let taskToolId, let tools):
            return "agentFileUpdated(session: \(sessionId.prefix(8)), task: \(taskToolId.prefix(12)), tools: \(tools.count))"
        case .chatItemUpdate(let update):
            return "chatItemUpdate(session: \(update.sessionId.prefix(8)), id: \(update.id.prefix(16)), mutation: \(update.mutation))"
        case .chatItemBatch(let updates):
            return "chatItemBatch(count: \(updates.count))"
        case .realtimeChatItemBatch(let updates):
            return "realtimeChatItemBatch(count: \(updates.count))"
        case .opencodePromptSubmitted(let sessionId, _, let prompt):
            return "opencodePromptSubmitted(session: \(sessionId.prefix(8)), prompt: \(prompt.prefix(40)))"
        }
    }
}
