// OpencodeQuestionReplyProvider.swift
// Nook
//
// Real Phase 1 answer channel for OpenCode: sends a `question.reply` command
// over the pid-scoped command socket; the plugin forwards it to opencode's
// /api/session/:id/question/:requestID/reply. Transport is fire-and-forget,
// so success is signalled back via the phase transition (see QuestionPanelView
// .onChange), not by this method returning.

import Foundation

final class OpencodeQuestionReplyProvider: QuestionReplyProvider, @unchecked Sendable {
    let provider: SessionProvider = .opencode
    let supportsInlineAnswer: Bool = true

    func sendAnswer(
        sessionId: String,
        requestId: String?,
        questions: [QuestionItem],
        answers: [[String]]
    ) async throws {
        guard let requestId else {
            throw QuestionReplyError.missingRequestId
        }

        // SessionStore is an actor and `sessions` is private; the public
        // lookup is `session(for:)`, awaited directly (no MainActor hop).
        // directory (session.cwd) pins the reply to the session's InstanceState
        // shard — the pid socket may be owned by a plugin load from another
        // project (see permission.reply note in opencode-plugin/index.js).
        let session = await SessionStore.shared.session(for: sessionId)
        // opencode 2.x: the plugin declares whether ctx.session.form.reply is
        // available. A capability that says formReply=false must fail loudly
        // here instead of pretending the fire-and-forget write succeeded.
        // 1.x sessions carry no capability and keep the legacy route.
        if let capabilities = session?.opencodeCapabilities, !capabilities.formReply {
            throw QuestionReplyError.unsupportedProvider
        }
        let payload: [String: Any] = [
            "cmd": "question.reply",
            "sessionId": sessionId,
            "requestId": requestId,
            "answers": answers,
            "directory": session?.cwd ?? ""
        ]

        // sendCommand is sync fire-and-forget (mirrors SessionMonitor's
        // permission.reply call sites); transport failure surfaces later via
        // the phase transition, not here.
        OpencodeCommandSocket.shared.sendCommand(payload, pid: session?.pid)
    }
}
