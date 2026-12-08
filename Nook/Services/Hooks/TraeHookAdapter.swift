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
                return .waitingForInput(sessionId: envelope.sessionId, cwd: envelope.cwd)
            }
            return .processingStarted(sessionId: envelope.sessionId, cwd: envelope.cwd)

        case "notification":
            // Trae reports awaiting-confirmation prompts through Notification.
            // Task-complete notifications are already covered by Stop.
            let type = envelope.notificationType?.lowercased() ?? ""
            let isAwaitingConfirmation = ["等待确认", "需要确认", "approval", "permission", "confirm"]
                .contains { type.contains($0) }
            return isAwaitingConfirmation
                ? .waitingForInput(sessionId: envelope.sessionId, cwd: envelope.cwd)
                : nil

        case "stop":
            return .stop(sessionId: envelope.sessionId, cwd: envelope.cwd, status: nil)

        default:
            return nil
        }
    }
}
