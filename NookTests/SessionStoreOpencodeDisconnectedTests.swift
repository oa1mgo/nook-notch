import Combine
import XCTest
@testable import Nook

/// opencode 2.x disconnected phase (decision B) and the compat outcomes.
/// Spec: docs/specs/2026-06-17-opencode-v1.17-compatibility-matrix.md §4.3.
@MainActor
final class SessionStoreOpencodeDisconnectedTests: XCTestCase {
    private let deadPid = Int(Int32.max)

    override func tearDown() async throws {
        await SessionStore.shared.resetForTesting()
        try await super.tearDown()
    }

    private func makeSession(
        _ store: SessionStore,
        id: String,
        capabilities: OpencodeCapabilities? = nil,
        pid: Int? = nil,
        cwd: String = "/tmp/proj"
    ) async {
        if let capabilities {
            await store.process(.opencodeCapabilitiesReceived(
                sessionId: id, cwd: cwd, pid: pid, protocolVersion: capabilities.protocolVersion,
                commandSocketOnly: capabilities.commandSocketOnly, formReply: capabilities.formReply
            ))
        }
        await store.process(.opencodePromptSubmitted(sessionId: id, cwd: cwd, prompt: "hello"))
    }

    private func addChatItem(_ store: SessionStore, id: String) async {
        await store.process(.realtimeChatItemBatch([
            ChatItemUpdate(
                id: "\(id)-text",
                sessionId: id,
                block: .assistantText("kept history"),
                ordering: .timestamp(Date()),
                mutation: .insert,
                provider: .opencode
            )
        ]))
    }

    // MARK: - capability

    /// The capability usually arrives before the session exists; it must be
    /// stashed and applied when the session is created, together with the
    /// plugin-injected pid (which owns the pid-scoped command socket).
    func testCapabilityStashAppliedWhenSessionIsCreatedLater() async {
        let store = SessionStore.shared
        await store.resetForTesting()

        await store.process(.opencodeCapabilitiesReceived(
            sessionId: "cap-stash", cwd: "/tmp/proj", pid: 777,
            protocolVersion: 2, commandSocketOnly: true, formReply: true
        ))
        await store.process(.opencodePromptSubmitted(sessionId: "cap-stash", cwd: "/tmp/proj", prompt: "hi"))

        let session = await store.session(for: "cap-stash")
        XCTAssertEqual(session?.opencodeCapabilities, OpencodeCapabilities(
            protocolVersion: 2, commandSocketOnly: true, formReply: true
        ))
        XCTAssertEqual(session?.pid, 777, "capability pid is the shared service pid")
        XCTAssertNil(session?.serverPort, "command-socket-only never gets a server port")
        XCTAssertNotNil(session?.opencodeCapabilitiesAt)
    }

    /// A capability for an already-registered session updates it and moves
    /// the session pid to the declared service pid.
    func testCapabilityUpdatesExistingSessionAndPid() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await makeSession(store, id: "cap-late")

        await store.process(.opencodeCapabilitiesReceived(
            sessionId: "cap-late", cwd: "/tmp/proj", pid: 9090,
            protocolVersion: 2, commandSocketOnly: true, formReply: true
        ))

        let session = await store.session(for: "cap-late")
        XCTAssertEqual(session?.pid, 9090)
        XCTAssertEqual(session?.opencodeCapabilities?.commandSocketOnly, true)
        XCTAssertNil(session?.serverPort)
    }

    /// A command-socket-only session must never be bound to the 4096–4098
    /// fallback port even if a serverPort event for its pid arrives.
    func testCommandSocketOnlySessionNeverBoundToServerPort() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await makeSession(
            store, id: "no-port",
            capabilities: OpencodeCapabilities(protocolVersion: 2, commandSocketOnly: true, formReply: true),
            pid: 555
        )

        await store.process(.opencodeServerPortReceived(sessionId: "no-port", port: 4096, version: nil, pid: 555))

        let session = await store.session(for: "no-port")
        XCTAssertNil(session?.serverPort, "command-socket-only session must ignore serverPort backfill")
    }

    /// A 1.x session (no capability declaration) still binds the port normally.
    func testLegacySessionStillBindsServerPort() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await makeSession(store, id: "legacy-port")
        await store.setSessionPidForTesting(sessionId: "legacy-port", pid: 556)

        await store.process(.opencodeServerPortReceived(sessionId: "legacy-port", port: 4096, version: nil, pid: 556))

        let session = await store.session(for: "legacy-port")
        XCTAssertEqual(session?.serverPort, 4096)
    }

    // MARK: - outcome stops

    /// `interrupted(reason:"shutdown")` moves the session into the
    /// disconnected phase: row + history kept, dead daemon binding cleared,
    /// no completion notification.
    func testShutdownInterruptedMovesSessionToDisconnectedKeepingHistory() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        let recorder = NotificationRecorder()
        let cancellable = store.completionNotificationsPublisher.sink { recorder.record($0) }
        defer { cancellable.cancel() }

        await makeSession(
            store, id: "disc",
            capabilities: OpencodeCapabilities(protocolVersion: 2, commandSocketOnly: true, formReply: true),
            pid: 4242
        )
        await addChatItem(store, id: "disc")
        await store.setSessionHostForTesting(sessionId: "disc", host: .terminal, resolvedForPid: 4242)
        let itemsBeforeDisconnect = await store.session(for: "disc")?.chatItems.count ?? 0
        XCTAssertGreaterThan(itemsBeforeDisconnect, 0)

        await store.process(.opencodeStoppedWithOutcome(
            sessionId: "disc", cwd: "/tmp/proj", outcome: .interrupted(reason: "shutdown")
        ))

        let session = await store.session(for: "disc")
        XCTAssertNotNil(session, "disconnected session keeps its row (decision B)")
        XCTAssertEqual(session?.phase, .disconnected)
        XCTAssertEqual(session?.chatItems.count, itemsBeforeDisconnect, "chat history survives disconnect")
        XCTAssertNil(session?.pid, "dead daemon pid must be cleared")
        XCTAssertNil(session?.host, "host badge must not hang on a dead pid")
        XCTAssertNil(session?.hostResolvedForPid)
        XCTAssertTrue(recorder.snapshot().isEmpty, "interrupted turn must not notify completion")
    }

    /// An idle session also moves to disconnected on shutdown (no active turn
    /// to finalize first).
    func testShutdownInterruptedMovesIdleSessionToDisconnected() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await makeSession(
            store, id: "disc-idle",
            capabilities: OpencodeCapabilities(protocolVersion: 2, commandSocketOnly: true, formReply: true),
            pid: 4243
        )
        await store.process(.opencodeStopped(sessionId: "disc-idle", cwd: "/tmp/proj"))
        var session = await store.session(for: "disc-idle")
        XCTAssertEqual(session?.phase, .idle)

        await store.process(.opencodeStoppedWithOutcome(
            sessionId: "disc-idle", cwd: "/tmp/proj", outcome: .interrupted(reason: "shutdown")
        ))
        session = await store.session(for: "disc-idle")
        XCTAssertEqual(session?.phase, .disconnected)
    }

    /// A failed or interrupted (non-shutdown) turn ends in idle with no
    /// completion notification; a completed turn still notifies exactly once.
    func testFailedAndInterruptedTurnsDoNotNotifyCompletion() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        let recorder = NotificationRecorder()
        let cancellable = store.completionNotificationsPublisher.sink { recorder.record($0) }
        defer { cancellable.cancel() }

        await makeSession(store, id: "failed")
        await store.process(.opencodeStoppedWithOutcome(
            sessionId: "failed", cwd: "/tmp/proj",
            outcome: .failed(OpencodeExecutionError(type: "provider.no-route", message: "no route", status: nil, response: nil, retryAfterMs: nil))
        ))
        var session = await store.session(for: "failed")
        XCTAssertEqual(session?.phase, .idle)
        XCTAssertTrue(recorder.snapshot().isEmpty, "failed turn must not notify")

        await makeSession(store, id: "intr-user")
        await store.process(.opencodeStoppedWithOutcome(
            sessionId: "intr-user", cwd: "/tmp/proj", outcome: .interrupted(reason: "user")
        ))
        session = await store.session(for: "intr-user")
        XCTAssertEqual(session?.phase, .idle)
        XCTAssertTrue(recorder.snapshot().isEmpty, "user-interrupted turn must not notify")

        await makeSession(store, id: "completed")
        await store.process(.opencodeStoppedWithOutcome(
            sessionId: "completed", cwd: "/tmp/proj", outcome: .completed
        ))
        XCTAssertEqual(recorder.snapshot().count, 1, "completed turn notifies once")
    }

    // MARK: - reversibility

    /// Same sessionID + cwd reappearing after a daemon restart revives the
    /// disconnected row instead of creating a duplicate, and the new
    /// capability pid replaces the cleared one.
    func testDisconnectedSessionRecoversWithoutDuplicate() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await makeSession(
            store, id: "revive",
            capabilities: OpencodeCapabilities(protocolVersion: 2, commandSocketOnly: true, formReply: true),
            pid: 1000
        )
        await addChatItem(store, id: "revive")
        let itemsBeforeDisconnect = await store.session(for: "revive")?.chatItems.count ?? 0
        await store.process(.opencodeStoppedWithOutcome(
            sessionId: "revive", cwd: "/tmp/proj", outcome: .interrupted(reason: "shutdown")
        ))
        let afterShutdown = await store.session(for: "revive")
        XCTAssertEqual(afterShutdown?.phase, .disconnected)

        // Daemon restarted: new pid declared, then the session goes busy.
        await store.process(.opencodeCapabilitiesReceived(
            sessionId: "revive", cwd: "/tmp/proj", pid: 2000,
            protocolVersion: 2, commandSocketOnly: true, formReply: true
        ))
        await store.process(.opencodeProcessingStarted(sessionId: "revive", cwd: "/tmp/proj"))

        let session = await store.session(for: "revive")
        XCTAssertEqual(session?.phase, .processing, "disconnected → processing must be allowed")
        XCTAssertEqual(session?.pid, 2000, "new daemon pid replaces the cleared pid")
        XCTAssertEqual(session?.chatItems.count, itemsBeforeDisconnect, "history preserved across reconnect")
        let all = await store.allSessions()
        XCTAssertEqual(all.filter { $0.sessionId == "revive" }.count, 1, "no duplicate row")
    }

    // MARK: - TTL

    /// A disconnected session is NOT `.ended`: recheckAllSessions keeps it
    /// until the disconnected TTL expires.
    func testDisconnectedSessionSurvivesRecheckWithinTTLAndExpiresAfterTTL() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await makeSession(
            store, id: "ttl",
            capabilities: OpencodeCapabilities(protocolVersion: 2, commandSocketOnly: true, formReply: true),
            pid: 3000
        )
        await store.process(.opencodeStoppedWithOutcome(
            sessionId: "ttl", cwd: "/tmp/proj", outcome: .interrupted(reason: "shutdown")
        ))
        let disconnected = await store.session(for: "ttl")
        XCTAssertEqual(disconnected?.phase, .disconnected)

        await store.recheckAllSessionsForTesting()
        let withinTTL = await store.session(for: "ttl")
        XCTAssertNotNil(withinTTL, "within TTL the row must survive recheckAllSessions")
        XCTAssertEqual(withinTTL?.phase, .disconnected)

        await store.setLastActivityForTesting(sessionId: "ttl", secondsAgo: 24 * 60 * 60 + 5)
        await store.recheckAllSessionsForTesting()
        let pastTTL = await store.session(for: "ttl")
        XCTAssertNil(pastTTL, "past TTL the disconnected session is removed")
    }

    // MARK: - pid exit decision

    /// 2.x: a dead shared-daemon pid disconnects the session instead of
    /// deleting it (decision B).
    func testCommandSocketOnlyDeadPidDisconnectsInsteadOfRemoving() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await makeSession(
            store, id: "pid-exit-2x",
            capabilities: OpencodeCapabilities(protocolVersion: 2, commandSocketOnly: true, formReply: true),
            pid: 4444
        )
        await addChatItem(store, id: "pid-exit-2x")
        let itemsBeforeDisconnect = await store.session(for: "pid-exit-2x")?.chatItems.count ?? 0
        await store.setSessionPidForTesting(sessionId: "pid-exit-2x", pid: deadPid)

        await store.recheckAllSessionsForTesting()

        let session = await store.session(for: "pid-exit-2x")
        XCTAssertNotNil(session, "2.x daemon exit must not remove the session")
        XCTAssertEqual(session?.phase, .disconnected)
        XCTAssertNil(session?.pid)
        XCTAssertEqual(session?.chatItems.count, itemsBeforeDisconnect)
    }

    /// 1.x: the pid is the user's TUI process — exiting still removes the
    /// session exactly as before.
    func testLegacyOpencodeDeadPidStillRemovesSession() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await makeSession(store, id: "pid-exit-1x")
        await store.setSessionPidForTesting(sessionId: "pid-exit-1x", pid: deadPid)

        await store.recheckAllSessionsForTesting()

        let session = await store.session(for: "pid-exit-1x")
        XCTAssertNil(session, "1.x semantics unchanged")
    }

    // MARK: - sessionRemoved

    func testSessionRemovedEventDeletesSession() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await makeSession(
            store, id: "removed",
            capabilities: OpencodeCapabilities(protocolVersion: 2, commandSocketOnly: true, formReply: true),
            pid: 6000
        )

        await store.process(.opencodeSessionRemoved(sessionId: "removed", cwd: "/tmp/proj", reason: "deleted"))

        let session = await store.session(for: "removed")
        XCTAssertNil(session, "genuine session.deleted removes the session immediately")
    }

    // MARK: - waiting-state terminal outcomes

    /// A failed turn must leave `.waitingForInput`: no answer can arrive after
    /// the run died, and that phase has no quiet-expiry timer.
    func testFailedTurnExitsWaitingForInput() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await makeSession(store, id: "wait-failed")
        await store.process(.opencodeWaitingForUserInput(
            sessionId: "wait-failed", cwd: "/tmp/proj",
            toolUseId: "tool-1",
            questions: [QuestionItem(
                question: "Proceed?",
                header: nil,
                options: [QuestionOption(label: "Yes", description: nil)],
                multiple: false,
                custom: true
            )],
            requestId: "que_1"
        ))
        var session = await store.session(for: "wait-failed")
        XCTAssertEqual(session?.phase, .waitingForInput)
        XCTAssertNotNil(session?.pendingQuestionContext)

        await store.process(.opencodeStoppedWithOutcome(
            sessionId: "wait-failed", cwd: "/tmp/proj",
            outcome: .failed(OpencodeExecutionError(
                type: "provider.no-route", message: "no route", status: nil,
                response: nil, retryAfterMs: nil
            ))
        ))

        session = await store.session(for: "wait-failed")
        XCTAssertEqual(session?.phase, .idle)
        XCTAssertNil(session?.pendingQuestionContext, "a dead question must not stay answerable")
        XCTAssertNil(session?.promptMeta)
    }

    /// Same for a user interruption while an approval prompt is pending.
    func testUserInterruptedTurnExitsWaitingForApproval() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await makeSession(store, id: "wait-approval")
        await store.process(.opencodePermissionRequested(
            sessionId: "wait-approval", cwd: "/tmp/proj",
            permission: "bash", requestId: "per_1", toolUseId: "tool-2",
            input: [:], inputSummary: "rm -rf build", alwaysPatterns: []
        ))
        var session = await store.session(for: "wait-approval")
        XCTAssertTrue(session?.phase.isWaitingForApproval == true)

        await store.process(.opencodeStoppedWithOutcome(
            sessionId: "wait-approval", cwd: "/tmp/proj", outcome: .interrupted(reason: "user")
        ))

        session = await store.session(for: "wait-approval")
        XCTAssertEqual(session?.phase, .idle)
        XCTAssertNil(session?.activePermission)
    }

    /// A plain duplicate `.stop` while waiting must NOT clobber the phase —
    /// only failure/interruption may end a waiting state.
    func testCompletedStopKeepsWaitingForInput() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await makeSession(store, id: "wait-completed")
        await store.process(.opencodeWaitingForUserInput(
            sessionId: "wait-completed", cwd: "/tmp/proj",
            toolUseId: "tool-3",
            questions: [QuestionItem(
                question: "Proceed?",
                header: nil,
                options: [QuestionOption(label: "Yes", description: nil)],
                multiple: false,
                custom: true
            )],
            requestId: "que_2"
        ))

        await store.process(.opencodeStoppedWithOutcome(
            sessionId: "wait-completed", cwd: "/tmp/proj", outcome: .completed
        ))

        let session = await store.session(for: "wait-completed")
        XCTAssertEqual(session?.phase, .waitingForInput)
        XCTAssertEqual(session?.pendingQuestionContext?.requestId, "que_2")
    }
}
