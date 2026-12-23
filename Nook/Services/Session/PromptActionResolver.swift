//
//  PromptActionResolver.swift
//  Nook
//
//  Single source of truth for "what can the user do with this waiting
//  prompt". Views only execute the returned action; they never re-derive it
//  from phase/provider/pending fields themselves.
//

import Foundation

enum PromptAction: Equatable {
    /// Claude / OpenCode permission can be answered through a live channel.
    case approvePermission
    /// OpenCode question can be answered inline.
    case replyQuestion
    /// No inline channel: send the user to the agent (terminal or desktop).
    case open
    /// Plain waiting or nowhere to go.
    case none
}

@MainActor
protocol PromptCapabilityResolving {
    /// Whether the prompt can be answered right now. This is a function of the
    /// live connection, not a stored capability on `SessionState`.
    func canReply(to prompt: PromptMeta, session: SessionState) -> Bool
}

struct LivePromptCapabilityResolver: PromptCapabilityResolving {
    func canReply(to prompt: PromptMeta, session: SessionState) -> Bool {
        switch (prompt.kind, session.provider) {
        case (.permission, .claude):
            guard let toolUseId = session.pendingToolId else { return false }
            return HookSocketServer.shared.hasPendingPermission(toolUseId: toolUseId)
        case (.permission, .opencode):
            return session.activePermission?.opencodeRequestId != nil
        case (.question, .opencode):
            guard session.pendingQuestionContext?.requestId != nil else { return false }
            // A 2.x plugin can declare that `ctx.session.form.reply` is missing
            // (`formReply == false`). Offering the inline reply then always
            // fails, so fall through to `.open` instead. A 1.x session sends no
            // capabilities at all — keep the legacy behaviour for it.
            return session.opencodeCapabilities?.formReply ?? true
        default:
            return false
        }
    }
}

/// Decision tree from the spec (§5.4):
///
/// - no `promptMeta` → `.none`
/// - permission/question + live channel → inline action
/// - permission/question without channel + destination → `.open`
/// - otherwise → `.none`
@MainActor
func promptAction(
    for session: SessionState,
    resolver: PromptCapabilityResolving,
    opener: SessionOpener
) -> PromptAction {
    guard let meta = session.promptMeta else { return .none }

    let canReply = resolver.canReply(to: meta, session: session)
    if canReply {
        switch meta.kind {
        case .permission: return .approvePermission
        case .question: return .replyQuestion
        }
    }

    return opener.destination(for: session) != nil ? .open : .none
}
