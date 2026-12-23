import XCTest
@testable import Nook

@MainActor
final class PromptActionResolverTests: XCTestCase {
    func testPermissionWithLiveChannelApprovesInline() {
        let session = makeSession(meta: PromptMeta(kind: .permission, toolName: "Bash"), host: .terminal, pid: 42)

        XCTAssertEqual(
            promptAction(for: session, resolver: StubCapability(result: true), opener: .live),
            .approvePermission
        )
    }

    func testPermissionWithoutChannelOpensAgent() {
        let session = makeSession(meta: PromptMeta(kind: .permission, toolName: "Bash"), host: .terminal, pid: 42)

        XCTAssertEqual(
            promptAction(for: session, resolver: StubCapability(result: false), opener: .live),
            .open
        )
    }

    func testQuestionWithLiveChannelRepliesInline() {
        let session = makeSession(
            meta: PromptMeta(kind: .question, toolName: "AskUserQuestion"),
            host: .desktop(bundleURL: URL(fileURLWithPath: "/Applications/Trae.app"))
        )

        XCTAssertEqual(
            promptAction(for: session, resolver: StubCapability(result: true), opener: .live),
            .replyQuestion
        )
    }

    func testQuestionWithoutChannelOpensAgent() {
        let session = makeSession(
            meta: PromptMeta(kind: .question, toolName: "AskUserQuestion"),
            host: .desktop(bundleURL: URL(fileURLWithPath: "/Applications/Trae.app"))
        )

        XCTAssertEqual(
            promptAction(for: session, resolver: StubCapability(result: false), opener: .live),
            .open
        )
    }

    func testPlainWaitingHasNoAction() {
        let session = makeSession(meta: nil, host: .terminal, pid: 42)

        XCTAssertEqual(
            promptAction(for: session, resolver: StubCapability(result: true), opener: .live),
            .none
        )
    }

    func testPromptWithoutDestinationHasNoAction() {
        let session = makeSession(meta: PromptMeta(kind: .permission), host: .unknown, provider: .claude)

        XCTAssertEqual(
            promptAction(for: session, resolver: StubCapability(result: false), opener: .live),
            .none
        )
    }

    private func makeSession(
        meta: PromptMeta?,
        host: SessionHost?,
        provider: SessionProvider = .claude,
        pid: Int? = nil
    ) -> SessionState {
        SessionState(
            sessionId: "session",
            provider: provider,
            cwd: "/tmp/project",
            pid: pid,
            host: host,
            hostResolvedForPid: pid,
            phase: .waitingForInput,
            promptMeta: meta
        )
    }
}

@MainActor
private struct StubCapability: PromptCapabilityResolving {
    let result: Bool

    func canReply(to prompt: PromptMeta, session: SessionState) -> Bool {
        result
    }
}
