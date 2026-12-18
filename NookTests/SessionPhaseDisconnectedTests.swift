//  SessionPhaseDisconnectedTests.swift
//  Nook
//
//  Spec: docs/specs/2026-06-17-opencode-v1.17-compatibility-matrix.md §4.3
//
//  The disconnected phase lets opencode 2.x command-socket-only sessions keep
//  their row and history when the shared opencode daemon goes away. It must
//  NOT reuse `.ended`: `SessionStore.recheckAllSessions()` deletes `.ended`
//  sessions within 3 seconds and `.ended` is terminal.
//
//  The dangerous failure mode is silent: `canTransition(to:)` ends with
//  `default: return self == next`, so a missing edge compiles fine but rejects
//  the transition at runtime. These tests pin both directions.

import XCTest
@testable import Nook

final class SessionPhaseDisconnectedTests: XCTestCase {

    // MARK: - Incoming edges (live -> disconnected)

    func testLivePhasesCanTransitionIntoDisconnected() {
        let approval = PermissionContext(
            toolUseId: "tool-1",
            toolName: "Bash",
            toolInput: nil,
            receivedAt: Date()
        )
        let sources: [SessionPhase] = [
            .idle,
            .processing,
            .waitingForInput,
            .waitingForApproval(approval),
            .waitingForTerminalApproval(approval),
            .compacting,
        ]

        for source in sources {
            XCTAssertTrue(
                source.canTransition(to: .disconnected),
                "\(source) should be able to transition into .disconnected"
            )
        }
    }

    func testDisconnectedCanTransitionToItself() {
        XCTAssertTrue(SessionPhase.disconnected.canTransition(to: .disconnected))
    }

    // MARK: - Outgoing edges (disconnected -> live)

    func testDisconnectedCanTransitionBackToProcessing() {
        XCTAssertTrue(SessionPhase.disconnected.canTransition(to: .processing))
    }

    func testDisconnectedCanTransitionBackToIdle() {
        XCTAssertTrue(SessionPhase.disconnected.canTransition(to: .idle))
    }

    // MARK: - `.ended` stays terminal and unreachable from disconnected

    func testEndedRemainsTerminal() {
        XCTAssertFalse(SessionPhase.ended.canTransition(to: .disconnected))
        XCTAssertFalse(SessionPhase.ended.canTransition(to: .idle))
        XCTAssertFalse(SessionPhase.ended.canTransition(to: .processing))
    }

    func testDisconnectedCanTransitionToEnded() {
        // `.ended` is the removal trigger, so a disconnected session must still
        // be able to reach it (e.g. a real end event arrives, or the user
        // closes the session). The pre-existing `case (_, .ended): return true`
        // rule already covers this.
        XCTAssertTrue(SessionPhase.disconnected.canTransition(to: .ended))
    }

    // MARK: - Equatable

    func testTwoDisconnectedPhasesCompareEqual() {
        XCTAssertEqual(SessionPhase.disconnected, SessionPhase.disconnected)
    }

    func testDisconnectedDoesNotCompareEqualToOtherPhases() {
        XCTAssertNotEqual(SessionPhase.disconnected, SessionPhase.idle)
        XCTAssertNotEqual(SessionPhase.disconnected, SessionPhase.ended)
        XCTAssertNotEqual(SessionPhase.disconnected, SessionPhase.processing)
    }

    // MARK: - Classification helpers

    func testDisconnectedIsNotActive() {
        XCTAssertFalse(SessionPhase.disconnected.isActive)
    }

    func testDisconnectedDoesNotNeedAttention() {
        XCTAssertFalse(SessionPhase.disconnected.needsAttention)
        XCTAssertFalse(SessionPhase.disconnected.isWaiting)
    }

    // MARK: - transition(to:) helper

    func testTransitionHelperReturnsDisconnectedForLivePhase() {
        XCTAssertEqual(SessionPhase.processing.transition(to: .disconnected), .disconnected)
    }

    func testTransitionHelperReturnsProcessingFromDisconnected() {
        XCTAssertEqual(SessionPhase.disconnected.transition(to: .processing), .processing)
    }
}
