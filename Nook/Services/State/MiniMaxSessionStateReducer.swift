//
//  MiniMaxSessionStateReducer.swift
//  Nook
//
//  MiniMax-specific lifecycle state transitions.
//

import Foundation

struct MiniMaxSessionStateReducer {
    enum Event: Sendable {
        case sessionStart(cwd: String)
        case processingStarted(cwd: String)
        case waitingForInput(cwd: String, meta: PromptMeta)
        case stop(cwd: String, status: String?)
    }

    struct Result: Sendable {
        var session: SessionState?
        var didCreateSession: Bool
        var debugMessage: String?
    }

    nonisolated static func reduce(
        existingSession: SessionState?,
        sessionId: String,
        event: Event
    ) -> Result {
        if let existingSession, existingSession.provider != .minimax {
            return Result(
                session: nil,
                didCreateSession: false,
                debugMessage: "[minimax-lifecycle] ignored provider-mismatch session=\(sessionId) existingProvider=\(existingSession.provider.rawValue)"
            )
        }

        switch event {
        case .sessionStart(let cwd):
            return processSessionStart(existingSession: existingSession, sessionId: sessionId, cwd: cwd)

        case .processingStarted(let cwd):
            return processProcessingStarted(existingSession: existingSession, sessionId: sessionId, cwd: cwd)

        case .waitingForInput(let cwd, let meta):
            return processWaitingForInput(existingSession: existingSession, sessionId: sessionId, cwd: cwd, meta: meta)

        case .stop(let cwd, let status):
            return processStop(existingSession: existingSession, sessionId: sessionId, cwd: cwd, status: status)
        }
    }

    private nonisolated static func processSessionStart(
        existingSession: SessionState?,
        sessionId: String,
        cwd: String
    ) -> Result {
        let isNewSession = existingSession == nil
        var session = resolvedMiniMaxSession(
            existingSession ?? createSession(sessionId: sessionId, cwd: cwd),
            cwd: cwd
        )

        session.lastActivity = Date()
        session.completionNotificationAt = nil
        if isNewSession || !session.phase.isActive {
            session.phase = .idle
        }

        return Result(
            session: session,
            didCreateSession: isNewSession,
            debugMessage: "[minimax-lifecycle] sessionStart session=\(sessionId) cwd=\(session.cwd) phase=\(session.phase)"
        )
    }

    private nonisolated static func processProcessingStarted(
        existingSession: SessionState?,
        sessionId: String,
        cwd: String
    ) -> Result {
        let isNewSession = existingSession == nil
        var session = resolvedMiniMaxSession(
            existingSession ?? createSession(sessionId: sessionId, cwd: cwd),
            cwd: cwd
        )

        session.lastActivity = Date()
        session.completionNotificationAt = nil
        if session.phase.canTransition(to: .processing) {
            session.phase = .processing
        }

        return Result(
            session: session,
            didCreateSession: isNewSession,
            debugMessage: "[minimax-lifecycle] processingStarted session=\(sessionId) cwd=\(session.cwd) phase=\(session.phase)"
        )
    }

    private nonisolated static func processWaitingForInput(
        existingSession: SessionState?,
        sessionId: String,
        cwd: String,
        meta: PromptMeta
    ) -> Result {
        let isNewSession = existingSession == nil
        var session = resolvedMiniMaxSession(
            existingSession ?? createSession(sessionId: sessionId, cwd: cwd),
            cwd: cwd
        )

        session.lastActivity = Date()
        session.completionNotificationAt = nil
        _ = session.enterWaiting(.waitingForInput, meta: meta)

        return Result(
            session: session,
            didCreateSession: isNewSession,
            debugMessage: "[minimax-lifecycle] waitingForInput session=\(sessionId) cwd=\(session.cwd) phase=\(session.phase) kind=\(meta.kind) tool=\(meta.toolName ?? "nil")"
        )
    }

    private nonisolated static func processStop(
        existingSession: SessionState?,
        sessionId: String,
        cwd: String,
        status: String?
    ) -> Result {
        let isNewSession = existingSession == nil
        var session = resolvedMiniMaxSession(
            existingSession ?? createSession(sessionId: sessionId, cwd: cwd),
            cwd: cwd
        )
        let now = Date()
        let normalizedStatus = status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasError = normalizedStatus == "error"
        // SessionEnd ("ended") finalizes the session without a completion
        // peek — the user quit the app, they don't need a "done" banner.
        let isSessionEnd = normalizedStatus == "ended"

        session.lastActivity = now
        session.phase = .idle
        session.completionNotificationAt = (hasError || isSessionEnd) ? nil : now
        finishDanglingTools(in: &session, hasError: hasError, isSessionEnd: isSessionEnd)
        session.toolTracker.inProgress.removeAll()

        return Result(
            session: session,
            didCreateSession: isNewSession,
            debugMessage: "[minimax-lifecycle] stop session=\(sessionId) cwd=\(session.cwd) status=\(normalizedStatus ?? "nil") phase=\(session.phase) items=\(session.chatItems.count)"
        )
    }

    private nonisolated static func createSession(sessionId: String, cwd: String) -> SessionState {
        SessionState(
            sessionId: sessionId,
            provider: .minimax,
            cwd: cwd,
            // Never derive a project name from an unresolved cwd ("/").
            projectName: cwd.isEmpty || cwd == "/" ? "" : URL(fileURLWithPath: cwd).lastPathComponent,
            phase: .idle
        )
    }

    private nonisolated static func resolvedMiniMaxSession(_ session: SessionState, cwd: String? = nil) -> SessionState {
        let incomingCwd: String? = {
            let trimmed = cwd?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }()
        // "/" is an unresolved cwd (the app process cwd), not a real project.
        let hasUnresolvedCwd = session.cwd.isEmpty || session.cwd == "/"
        let resolvedCwd = hasUnresolvedCwd ? (incomingCwd ?? session.cwd) : session.cwd

        guard session.provider != .minimax || session.cwd != resolvedCwd else {
            return session
        }

        return SessionState(
            sessionId: session.sessionId,
            provider: .minimax,
            cwd: resolvedCwd,
            projectName: resolvedCwd.isEmpty || resolvedCwd == "/" ? session.projectName : URL(fileURLWithPath: resolvedCwd).lastPathComponent,
            pid: session.pid,
            tty: session.tty,
            isInTmux: session.isInTmux,
            host: session.host,
            hostResolvedForPid: session.hostResolvedForPid,
            phase: session.phase,
            promptMeta: session.promptMeta,
            chatItems: session.chatItems,
            toolTracker: session.toolTracker,
            subagentState: session.subagentState,
            conversationInfo: session.conversationInfo,
            needsClearReconciliation: session.needsClearReconciliation,
            pendingQuestionContext: session.pendingQuestionContext,
            completionNotificationAt: session.completionNotificationAt,
            lastActivity: session.lastActivity,
            createdAt: session.createdAt
        )
    }

    private nonisolated static func finishDanglingTools(
        in session: inout SessionState,
        hasError: Bool,
        isSessionEnd: Bool
    ) {
        // A failed turn errors; a quit mid-turn never completed its tools, so it
        // must not paint them as successes either.
        let terminalStatus: ToolStatus = hasError ? .error : (isSessionEnd ? .interrupted : .success)

        for index in session.chatItems.indices {
            guard case .toolCall(var tool) = session.chatItems[index].type,
                  tool.status == .running || tool.status == .waitingForApproval else {
                continue
            }

            tool.status = terminalStatus
            session.chatItems[index] = ChatHistoryItem(
                id: session.chatItems[index].id,
                type: .toolCall(tool),
                timestamp: session.chatItems[index].timestamp
            )
        }
    }
}
