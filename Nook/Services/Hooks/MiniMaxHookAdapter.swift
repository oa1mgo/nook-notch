//
//  MiniMaxHookAdapter.swift
//  Nook
//
//  Maps MiniMax hook envelopes to the lifecycle event set used by Nook.
//

import Foundation

enum MiniMaxHookAdapter {
    static func adapt(_ envelope: MiniMaxHookEnvelope) -> MiniMaxSessionEvent? {
        guard envelope.isMiniMaxPayload else { return nil }

        switch envelope.normalizedEventName {
        case "sessionstart":
            return .sessionStart(sessionId: envelope.sessionId, cwd: envelope.cwd)

        case "userpromptsubmit", "posttooluse", "subagentstart", "subagentstop":
            return .processingStarted(sessionId: envelope.sessionId, cwd: envelope.cwd)

        case "pretooluse":
            if ToolKind.classify(envelope.toolName) == .askUserQuestion {
                return .waitingForInput(
                    sessionId: envelope.sessionId,
                    cwd: envelope.cwd,
                    meta: PromptMeta(kind: .question, toolName: envelope.toolName)
                )
            }
            return .processingStarted(sessionId: envelope.sessionId, cwd: envelope.cwd)

        case "permissionrequest":
            // MiniMax Code reports permission prompts here (no Notification
            // event). The bridge is fire-and-forget, so this is display-only:
            // surface it as "needs input" without offering an inline approve.
            return .waitingForInput(
                sessionId: envelope.sessionId,
                cwd: envelope.cwd,
                meta: PromptMeta(kind: .permission, toolName: envelope.toolName)
            )

        case "stop":
            return .stop(sessionId: envelope.sessionId, cwd: envelope.cwd, status: nil)

        case "sessionend":
            // The app/session closed. Finalize without a completion peek.
            return .stop(sessionId: envelope.sessionId, cwd: envelope.cwd, status: "ended")

        default:
            return nil
        }
    }
}
