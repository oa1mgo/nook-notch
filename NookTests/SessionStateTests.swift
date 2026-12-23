import XCTest
@testable import Nook

final class SessionStateTests: XCTestCase {
    func testTerminalApprovalExposesActivePermissionAndPendingFields() {
        let context = PermissionContext(
            toolUseId: "tool-1",
            toolName: "Bash",
            toolInput: ["command": AnyCodable("rm -rf build")],
            receivedAt: fixedDate(10)
        )
        let session = SessionState(
            sessionId: "session",
            cwd: "/tmp/project",
            phase: .waitingForTerminalApproval(context)
        )

        XCTAssertEqual(session.activePermission?.toolUseId, "tool-1")
        XCTAssertEqual(session.pendingToolId, "tool-1")
        XCTAssertEqual(session.pendingToolName, "Bash")
        XCTAssertEqual(session.pendingToolInput, "rm -rf build")
        XCTAssertTrue(session.needsAttention)
        XCTAssertTrue(session.canInteract)
    }

    func testTerminalApprovalCanTransitionBackToProcessingOrIdle() {
        let context = PermissionContext(
            toolUseId: "tool-1",
            toolName: "Bash",
            toolInput: nil,
            receivedAt: fixedDate(10)
        )
        let phase = SessionPhase.waitingForTerminalApproval(context)

        XCTAssertTrue(phase.canTransition(to: .processing))
        XCTAssertTrue(phase.canTransition(to: .idle))
        XCTAssertTrue(phase.canTransition(to: .waitingForInput))
        XCTAssertTrue(phase.isWaitingForTerminalApproval)
    }

    // MARK: - Prompt metadata

    func testLeavingWaitingClearsPromptMeta() {
        var session = SessionState(
            sessionId: "session",
            cwd: "/tmp/project",
            phase: .waitingForInput,
            promptMeta: PromptMeta(kind: .question, toolName: "AskUserQuestion")
        )

        session.phase = .processing

        XCTAssertNil(session.promptMeta)
    }

    func testEnterWaitingRewritesMetaOnWaitingToWaiting() {
        let context = PermissionContext(
            toolUseId: "tool-1",
            toolName: "Bash",
            toolInput: nil,
            receivedAt: fixedDate(10)
        )
        var session = SessionState(
            sessionId: "session",
            cwd: "/tmp/project",
            phase: .waitingForInput,
            promptMeta: PromptMeta(kind: .question, toolName: "AskUserQuestion")
        )

        XCTAssertTrue(
            session.enterWaiting(
                .waitingForApproval(context),
                meta: PromptMeta(kind: .permission, toolName: "Bash")
            )
        )
        XCTAssertEqual(session.promptMeta, PromptMeta(kind: .permission, toolName: "Bash"))

        // Kindless waiting must clear stale metadata (`meta == nil`).
        XCTAssertTrue(session.enterWaiting(.waitingForApproval(context), meta: nil))
        XCTAssertNil(session.promptMeta)
    }

    func testEnterWaitingAcceptsNewWaitingTransitions() {
        let context = PermissionContext(
            toolUseId: "tool-1",
            toolName: "Bash",
            toolInput: nil,
            receivedAt: fixedDate(10)
        )

        XCTAssertTrue(SessionPhase.idle.canTransition(to: .waitingForInput))
        XCTAssertTrue(SessionPhase.waitingForInput.canTransition(to: .waitingForApproval(context)))
        XCTAssertTrue(SessionPhase.waitingForInput.canTransition(to: .waitingForTerminalApproval(context)))
    }

    func testInitPreservesPromptMeta() {
        let meta = PromptMeta(kind: .question, toolName: "AskUserQuestion")
        let session = SessionState(
            sessionId: "session",
            cwd: "/tmp/project",
            phase: .waitingForInput,
            promptMeta: meta
        )

        XCTAssertEqual(session.promptMeta, meta)
    }

    func testEnterWaitingRejectsNonWaitingTarget() {
        var session = SessionState(
            sessionId: "session",
            cwd: "/tmp/project",
            phase: .processing
        )

        XCTAssertFalse(session.enterWaiting(.processing, meta: PromptMeta(kind: .permission)))
        XCTAssertEqual(session.phase, .processing)
        XCTAssertNil(session.promptMeta)
    }

    // MARK: - Hook event prompt classification

    func testPermissionRequestClassifiesAsPermission() {
        let event = hookEvent(event: "PermissionRequest", status: "waiting_for_approval", tool: "Bash")

        XCTAssertEqual(event.promptMeta, PromptMeta(kind: .permission, toolName: "Bash"))
    }

    func testAskUserQuestionPermissionRequestClassifiesAsQuestion() {
        let event = hookEvent(event: "PermissionRequest", status: "waiting_for_approval", tool: "AskUserQuestion")

        XCTAssertEqual(event.promptMeta, PromptMeta(kind: .question, toolName: "AskUserQuestion"))
    }

    func testAskUserQuestionPreToolUseClassifiesAsQuestion() {
        let event = hookEvent(event: "PreToolUse", status: "waiting_for_input", tool: "AskUserQuestion")

        XCTAssertEqual(event.promptMeta, PromptMeta(kind: .question, toolName: "AskUserQuestion"))
    }

    func testPlainWaitingForInputHasNoPromptMeta() {
        let event = hookEvent(event: "PreToolUse", status: "waiting_for_input", tool: "ExitPlanMode")

        XCTAssertNil(event.promptMeta)
    }

    private func hookEvent(event: String, status: String, tool: String?) -> HookEvent {
        HookEvent(
            sessionId: "session",
            cwd: "/tmp/project",
            event: event,
            status: status,
            pid: nil,
            tty: nil,
            tool: tool,
            toolInput: nil,
            toolUseId: nil,
            notificationType: nil,
            message: nil
        )
    }
}
