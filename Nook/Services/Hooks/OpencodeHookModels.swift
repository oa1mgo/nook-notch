//
//  OpencodeHookModels.swift
//  Nook
//
//  OpenCode bus event envelope and the narrow Nook event surface.
//
//  The plugin (Resources/opencode-plugin/index.js) forwards every bus
//  event with `origin: "opencode"`.  We decode the socket payload into
//  OpencodeHookEnvelope and then let the adapter filter + normalise
//  into OpencodeSessionEvent — only the 5 events Nook tracks.
//

import Foundation

/// Raw envelope received from the Nook OpenCode plugin over the Unix socket.
struct OpencodeHookEnvelope: Decodable, Sendable {
    let origin: String
    let type: String
    let properties: [String: AnyCodable]?
}

/// What an opencode instance can do, declared by the plugin's
/// `opencode.capabilities` event.
///
/// 1.x sessions never declare this — `nil` means "no declaration", which is
/// how every 1.x code path keeps working unchanged.
struct OpencodeCapabilities: Sendable, Equatable {
    /// The opencode protocol version. 2 for the renamed 2.x vocabulary.
    let protocolVersion: Int

    /// The instance exposes no HTTP server port, so prompts must be sent
    /// through the command socket.
    ///
    /// This cannot be inferred from a missing `serverPort`: a 1.x TUI started
    /// without `--port` also has none. The plugin must declare it.
    let commandSocketOnly: Bool

    /// `ctx.session.form.reply` is available for answering questions.
    ///
    /// Verified on 2.5.1 (2026-12-17): the call resolves and opencode emits
    /// `form.replied` with the submitted answer.
    let formReply: Bool
}

/// Error payload carried by an opencode 2.x failed execution.
///
/// Mirrors the shape opencode emits on `session.execution.failed`:
/// `{ type, message, status?, response?, retryAfterMs? }`.
struct OpencodeExecutionError: Sendable, Equatable {
    let type: String
    let message: String
    let status: Int?
    let response: String?
    let retryAfterMs: Int?
}

/// Normalised event surface — the only OpenCode events Nook currently cares about.
///
/// Mirrors CodexSessionEvent so the two integrations share the same
/// session-tracking machinery inside SessionStore.
///
/// `messageId` on chat-item-producing events (assistantThinking/Text, preTool,
/// postTool, userPromptSubmitted) carries the opencode message ID for use by
/// OpencodeChatItemAdapter's BlockOrdering. It is optional with a default of
/// nil so existing call sites continue to compile without changes.
enum OpencodeSessionEvent: Sendable {
    /// `provisional: true` marks a session id guessed by the plugin's
    /// session.list() fallback (status() returned empty) rather than
    /// confirmed by opencode. SessionStore drops an inactive provisional
    /// entry when the same pid later starts a different session — the
    /// `--port` connect case where the TUI creates a new session instead of
    /// resuming the guessed one. `pid` is the plugin-injected instance pid
    /// used to match provisional entries against real session.created events.
    case sessionStart(sessionId: String, cwd: String, provisional: Bool = false, pid: Int? = nil)
    /// The opencode session's display title (auto-generated name). Emitted on
    /// session.created and every later session.updated, since opencode renames
    /// the session after the first turn.
    case sessionTitle(sessionId: String, title: String)
    case userPromptSubmitted(sessionId: String, cwd: String, prompt: String?, messageId: String? = nil)
    case processingStarted(sessionId: String, cwd: String)
    /// OpenCode is showing an ask_user_question dialog. `requestId` is the
    /// question request id (top-level `event.id` == `properties.id`, format
    /// `que_xxx`) used to reply via the plugin command socket. `toolUseId` is
    /// the `question` tool call id when the prompt came from a tool call.
    /// `questions` carries the full question + options payload so the notch
    /// panel can render the choices without re-reading the transcript.
    case waitingForUserInput(sessionId: String, cwd: String, toolUseId: String, questions: [QuestionItem], requestId: String?)
    case assistantThinking(sessionId: String, cwd: String, text: String, messageId: String? = nil)
    /// Streaming assistant reasoning (thinking) — emitted on every
    /// `message.part.delta` when the delta is routed into the reasoning buffer.
    /// `text` is the FULL accumulated reasoning text so far, so the consumer
    /// can upsert a single chat item per messageID instead of appending chunks.
    /// The messageID is pre-marked in `emittedReasoningMessages`, which makes
    /// the final `message.part.updated(type=reasoning)` event and the safety
    /// net flushes skip this messageID (no duplicate emit).
    case assistantThinkingStreaming(sessionId: String, cwd: String, text: String, messageId: String)
    case assistantText(sessionId: String, cwd: String, text: String, messageId: String? = nil)
    /// Streaming assistant text — emitted on every `message.part.delta` after
    /// the delta is accumulated into the buffer. `text` is the FULL accumulated
    /// text so far (not just the delta), so the consumer can upsert a single
    /// chat item per messageID instead of appending chunks. The messageID is
    /// pre-marked in `emittedTextMessages`, which makes the finish=stop flush
    /// and the session-idle safety net skip it (no duplicate emit).
    case assistantTextStreaming(sessionId: String, cwd: String, text: String, messageId: String)
    /// Retract a previously streamed assistant text for this messageID.
    /// Used when `question.asked` tags the parent message as suppressed AFTER
    /// its text has already been streamed into the chat view — the streaming
    /// item must be removed or the question prompt would linger visibly.
    case assistantStreamingCancelled(sessionId: String, messageId: String)
    case preTool(sessionId: String, cwd: String, toolName: String, toolUseId: String?, inputSummary: String?, input: [String: String] = [:], messageId: String? = nil)
    case postTool(sessionId: String, cwd: String, toolName: String, toolUseId: String?, inputSummary: String?, output: String? = nil, error: String? = nil, messageId: String? = nil)
    case image(sessionId: String, cwd: String, mediaType: String, base64Data: String, messageId: String? = nil)
    case permissionAsked(sessionId: String, cwd: String, requestId: String, toolName: String, toolUseId: String?, input: [String: String], inputSummary: String?, alwaysPatterns: [String])
    /// opencode resolved a permission request on its own — answered in the
    /// TUI, replied by another client, or auto-replied by `opencode run`
    /// (`--auto` → "once", plain run → "reject"). This is the only reliable
    /// signal that Nook's approval bar must be dismissed.
    case permissionReplied(sessionId: String, requestId: String, reply: String)
    case serverPortReceived(sessionId: String, port: Int, version: String?, pid: Int?)
    case stop(sessionId: String, cwd: String)

    // MARK: - opencode 2.x compatibility events
    //
    // The 1.x event surface cannot express a 2.x terminal outcome, a
    // command-socket-only session, or an explicit removal. These events carry
    // the information the plugin synthesised from the renamed 2.x vocabulary.
    // See docs/specs/2026-06-17-opencode-v1.17-compatibility-matrix.md §4.1.

    /// The plugin declared what the opencode instance can do.
    ///
    /// `protocol` is 2 for the renamed 2.x vocabulary. `commandSocketOnly`
    /// means the instance exposes no HTTP server port, so prompts must go
    /// through the command socket — it cannot be inferred from a missing
    /// serverPort, because a 1.x TUI may also lack one. `formReply` says
    /// whether `ctx.session.form.reply` is available for answering questions.
    ///
    /// The plugin sends this before the first compatible event of a session,
    /// so the capability must be stashed by session id even if the session
    /// itself is not registered yet.
    case capabilitiesReceived(sessionId: String, cwd: String, pid: Int?, protocolVersion: Int, commandSocketOnly: Bool, formReply: Bool)

    /// A 2.x execution ended in failure. `error` carries opencode's error
    /// payload (type / message and optionally status, response, retryAfterMs).
    /// A failed turn is a terminal outcome, but it is NOT a completion: the
    /// user must not get a "done" notification for a failed run.
    case executionFailed(sessionId: String, cwd: String, error: OpencodeExecutionError)

    /// A 2.x execution was interrupted. `reason` is one of
    /// "user" / "shutdown" / "superseded" / "inactivity"; the specific reason
    /// goes to debug output and the status subtitle rather than becoming four
    /// provider branches.
    case executionInterrupted(sessionId: String, cwd: String, reason: String)

    /// The session was genuinely deleted (opencode `session.deleted`). This is
    /// the only removal source under decision B — `location.shutdown` marks a
    /// session disconnected instead.
    case sessionRemoved(sessionId: String, cwd: String, reason: String)

    // MARK: - Subagent events
    // All subagent events are scoped to the PARENT session — the adapter
    // already rewrites child session ids before emitting these. Subagent
    // tool events carry the call id from the child's message stream (kept
    // as the subagent tool id) so postTool status updates can correlate.
    case subagentStarted(sessionId: String, taskToolId: String)
    case subagentToolExecuted(sessionId: String, tool: SubagentToolCall)
    case subagentToolCompleted(sessionId: String, toolId: String, status: ToolStatus)
    case subagentStopped(sessionId: String, taskToolId: String)
}
