//
//  PeekStatusResolver.swift
//  Nook
//
//  Pure derivations for the live agent peek: one-line status text and
//  stable multi-agent selection. Kept free of view/coordinator state so it
//  can be unit tested.
//

import Foundation

enum PeekStatusResolver {
    /// A resolved live-peek target.
    struct Target: Equatable {
        let session: SessionState
    }

    // MARK: - Status Text

    /// One-line description of what a session is currently doing.
    /// Only the phases reachable from `activeSessions(in:)` are covered.
    static func describe(_ session: SessionState) -> String {
        if session.phase.isWaitingForApproval || session.phase.isWaitingForTerminalApproval {
            return "Waiting for approval"
        }
        if session.phase == .compacting {
            return "Compacting…"
        }
        if session.phase == .processing {
            if let tool = session.toolTracker.inProgress.values.max(by: { $0.startTime < $1.startTime }) {
                return describeTool(tool.name)
            }
            return "Thinking…"
        }
        // Unreachable when called on `activeSessions` output.
        return "Thinking…"
    }

    /// Primary label for a persistent live peek. Approval states always win
    /// (the user must act); otherwise the session title is shown so rotating
    /// between sessions is meaningful. Status text is only a fallback.
    static func liveLabel(_ session: SessionState) -> String {
        if session.phase.isWaitingForApproval || session.phase.isWaitingForTerminalApproval {
            return "Waiting for approval"
        }
        if let summary = session.conversationInfo.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty, summary != "/" {
            return summary
        }
        if let firstPrompt = session.conversationInfo.firstUserMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !firstPrompt.isEmpty, firstPrompt != "/" {
            return firstPrompt
        }
        let project = session.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !project.isEmpty, project != "/" {
            return project
        }
        return describe(session)
    }

    private static func describeTool(_ rawName: String) -> String {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        // Provider tool names differ in casing (Claude "Bash" vs opencode "bash").
        switch name.lowercased() {
        case "bash", "bashoutput":
            return "Running command"
        case "edit", "write", "multiedit", "notebookedit":
            return "Editing file"
        case "read":
            return "Reading files"
        case "grep", "glob":
            return "Searching"
        case "task":
            return "Delegating"
        case "webfetch", "websearch":
            return "Browsing"
        default:
            guard !name.isEmpty else { return "Running command" }
            let display = name.count > 12 ? String(name.prefix(12)) : name
            return "Running \(display)"
        }
    }

    // MARK: - Selection

    /// Sessions that are working or waiting for approval, approval first
    /// (needs user action), then most recent activity, then provider
    /// priority and `stableId` so the order never jitters.
    static func activeSessions(in instances: [SessionState]) -> [SessionState] {
        instances
            .filter { isActive($0.phase) }
            .sorted { lhs, rhs in
                let lhsApproval = isApproval(lhs.phase)
                let rhsApproval = isApproval(rhs.phase)
                if lhsApproval != rhsApproval {
                    return lhsApproval
                }
                if lhs.lastActivity != rhs.lastActivity {
                    return lhs.lastActivity > rhs.lastActivity
                }
                let lhsRank = providerRank(lhs.provider)
                let rhsRank = providerRank(rhs.provider)
                if lhsRank != rhsRank {
                    return lhsRank < rhsRank
                }
                return lhs.stableId < rhs.stableId
            }
    }

    /// Refresh path: keep showing the cursor's session while it is still
    /// active, otherwise fall back to the most relevant one.
    static func current(in instances: [SessionState], cursor: String?) -> Target? {
        let active = activeSessions(in: instances)
        guard let first = active.first else { return nil }
        if let cursor, let match = active.first(where: { $0.stableId == cursor }) {
            return Target(session: match)
        }
        return Target(session: first)
    }

    /// Rotation path: return the most relevant session that has not been shown
    /// yet; nil means every active session had a turn and the peek can close.
    /// Progress is tracked by session id rather than by the cursor's index,
    /// because `activeSessions` re-sorts on `lastActivity` and a tool event can
    /// otherwise move an unseen session ahead of the cursor.
    static func next(in instances: [SessionState], shown: Set<String>) -> Target? {
        let active = activeSessions(in: instances)
        guard let target = active.first(where: { !shown.contains($0.stableId) }) else {
            return nil
        }
        return Target(session: target)
    }

    // MARK: - Helpers

    private static func isActive(_ phase: SessionPhase) -> Bool {
        switch phase {
        case .processing, .compacting, .waitingForApproval, .waitingForTerminalApproval:
            return true
        case .idle, .waitingForInput, .ended:
            return false
        case .disconnected:
            return false
        }
    }

    private static func isApproval(_ phase: SessionPhase) -> Bool {
        phase.isWaitingForApproval || phase.isWaitingForTerminalApproval
    }

    private static func providerRank(_ provider: SessionProvider) -> Int {
        switch provider {
        case .claude: return 0
        case .codex: return 1
        case .opencode: return 2
        case .cursor: return 3
        case .antigravity: return 4
        case .trae: return 5
        case .workbuddy: return 6
        case .minimax: return 7
        }
    }
}
