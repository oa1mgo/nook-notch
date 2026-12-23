//
//  TraeSessionStateReducer.swift
//  Nook
//
//  Trae-specific lifecycle state transitions.
//

import Foundation

struct TraeSessionStateReducer {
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
        if let existingSession, existingSession.provider != .trae {
            return Result(
                session: nil,
                didCreateSession: false,
                debugMessage: "[trae-lifecycle] ignored provider-mismatch session=\(sessionId) existingProvider=\(existingSession.provider.rawValue)"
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
        var session = resolvedTraeSession(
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
            debugMessage: "[trae-lifecycle] sessionStart session=\(sessionId) cwd=\(session.cwd) phase=\(session.phase)"
        )
    }

    private nonisolated static func processProcessingStarted(
        existingSession: SessionState?,
        sessionId: String,
        cwd: String
    ) -> Result {
        let isNewSession = existingSession == nil
        var session = resolvedTraeSession(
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
            debugMessage: "[trae-lifecycle] processingStarted session=\(sessionId) cwd=\(session.cwd) phase=\(session.phase)"
        )
    }

    private nonisolated static func processWaitingForInput(
        existingSession: SessionState?,
        sessionId: String,
        cwd: String,
        meta: PromptMeta
    ) -> Result {
        let isNewSession = existingSession == nil
        var session = resolvedTraeSession(
            existingSession ?? createSession(sessionId: sessionId, cwd: cwd),
            cwd: cwd
        )

        session.lastActivity = Date()
        session.completionNotificationAt = nil
        _ = session.enterWaiting(.waitingForInput, meta: meta)

        return Result(
            session: session,
            didCreateSession: isNewSession,
            debugMessage: "[trae-lifecycle] waitingForInput session=\(sessionId) cwd=\(session.cwd) phase=\(session.phase) kind=\(meta.kind) tool=\(meta.toolName ?? "nil")"
        )
    }

    private nonisolated static func processStop(
        existingSession: SessionState?,
        sessionId: String,
        cwd: String,
        status: String?
    ) -> Result {
        let isNewSession = existingSession == nil
        var session = resolvedTraeSession(
            existingSession ?? createSession(sessionId: sessionId, cwd: cwd),
            cwd: cwd
        )
        let now = Date()
        let normalizedStatus = status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasError = normalizedStatus == "error"

        session.lastActivity = now
        session.phase = .idle
        session.completionNotificationAt = hasError ? nil : now
        finishDanglingTools(in: &session, hasError: hasError)
        session.toolTracker.inProgress.removeAll()

        return Result(
            session: session,
            didCreateSession: isNewSession,
            debugMessage: "[trae-lifecycle] stop session=\(sessionId) cwd=\(session.cwd) status=\(normalizedStatus ?? "nil") phase=\(session.phase) items=\(session.chatItems.count)"
        )
    }

    private nonisolated static func createSession(sessionId: String, cwd: String) -> SessionState {
        SessionState(
            sessionId: sessionId,
            provider: .trae,
            cwd: cwd,
            // Never derive a project name from an unresolved cwd ("/").
            projectName: cwd.isEmpty || cwd == "/" ? "" : URL(fileURLWithPath: cwd).lastPathComponent,
            phase: .idle
        )
    }

    private nonisolated static func resolvedTraeSession(_ session: SessionState, cwd: String? = nil) -> SessionState {
        let incomingCwd: String? = {
            let trimmed = cwd?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }()
        // "/" is an unresolved cwd (the app process cwd), not a real project.
        let hasUnresolvedCwd = session.cwd.isEmpty || session.cwd == "/"
        let resolvedCwd = hasUnresolvedCwd ? (incomingCwd ?? session.cwd) : session.cwd

        guard session.provider != .trae || session.cwd != resolvedCwd else {
            return session
        }

        return SessionState(
            sessionId: session.sessionId,
            provider: .trae,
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

    private nonisolated static func finishDanglingTools(in session: inout SessionState, hasError: Bool) {
        let terminalStatus: ToolStatus = hasError ? .error : .success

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
