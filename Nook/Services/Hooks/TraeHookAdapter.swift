//
//  TraeHookAdapter.swift
//  Nook
//
//  Maps Trae hook envelopes to the lifecycle event set used by Nook.
//

import Foundation

enum TraeHookAdapter {
    static func adapt(_ envelope: TraeHookEnvelope) -> TraeSessionEvent? {
        guard envelope.isTraePayload else { return nil }

        switch envelope.normalizedEventName {
        case "sessionstart":
            return .sessionStart(sessionId: envelope.sessionId, cwd: envelope.cwd)

        case "userpromptsubmit", "posttooluse":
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

        case "notification":
            // Trae reports awaiting-confirmation prompts through Notification.
            // Task-complete notifications are already covered by Stop.
            // Questions and permissions share `waitingForInput`, so the kind
            // must come from the notification type, not the phase.
            let type = envelope.notificationType?.lowercased() ?? ""
            if type.contains("ask_user_question") {
                return .waitingForInput(
                    sessionId: envelope.sessionId,
                    cwd: envelope.cwd,
                    meta: PromptMeta(kind: .question)
                )
            }
            let isAwaitingConfirmation = [
                "等待确认", "需要确认",
                "approval", "permission", "confirm",
            ].contains { type.contains($0) }
            return isAwaitingConfirmation
                ? .waitingForInput(
                    sessionId: envelope.sessionId,
                    cwd: envelope.cwd,
                    meta: PromptMeta(kind: .permission, toolName: envelope.toolName)
                )
                : nil

        case "stop":
            return .stop(sessionId: envelope.sessionId, cwd: envelope.cwd, status: nil)

        default:
            return nil
        }
    }
}
