//
//  AntigravityHookAdapter.swift
//  Nook
//
//  Maps Antigravity hook envelopes to the lifecycle event set used by Nook.
//

import Foundation

enum AntigravityHookAdapter {
    static func adapt(_ envelope: AntigravityHookEnvelope) -> AntigravitySessionEvent? {
        guard envelope.isAntigravityPayload else { return nil }

        switch envelope.normalizedEventName {
        case "sessionstart":
            return .sessionStart(sessionId: envelope.sessionId, cwd: envelope.cwd, pid: envelope.pid)

        case "pretooluse":
            if ToolKind.classify(envelope.toolName) == .askUserQuestion {
                return .waitingForInput(
                    sessionId: envelope.sessionId,
                    cwd: envelope.cwd,
                    meta: PromptMeta(kind: .question, toolName: envelope.toolName),
                    pid: envelope.pid
                )
            }
            return .processingStarted(sessionId: envelope.sessionId, cwd: envelope.cwd, pid: envelope.pid)

        case "preinvocation", "postinvocation", "posttooluse":
            return .processingStarted(sessionId: envelope.sessionId, cwd: envelope.cwd, pid: envelope.pid)

        case "stop":
            return .stop(
                sessionId: envelope.sessionId,
                cwd: envelope.cwd,
                terminationReason: envelope.terminationReason,
                error: envelope.errorSummary,
                pid: envelope.pid
            )

        default:
            return nil
        }
    }
}
