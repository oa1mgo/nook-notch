// QuestionReplyProviderTests.swift
// NookTests
//
// Unit tests for the question-reply providers and registry.

import XCTest
@testable import Nook

@MainActor
final class QuestionReplyProviderTests: XCTestCase {
    override func tearDown() async throws {
        await SessionStore.shared.resetForTesting()
        try await super.tearDown()
    }

    private func makeSession(provider: SessionProvider) -> SessionState {
        SessionState(
            sessionId: "session-\(provider.rawValue)",
            provider: provider,
            cwd: "/tmp/project"
        )
    }

    private func registerOpencodeSession(
        id: String,
        capabilities: OpencodeCapabilities?
    ) async {
        let store = SessionStore.shared
        if let capabilities {
            await store.process(.opencodeCapabilitiesReceived(
                sessionId: id, cwd: "/tmp/project", pid: 4242,
                protocolVersion: capabilities.protocolVersion,
                commandSocketOnly: capabilities.commandSocketOnly,
                formReply: capabilities.formReply
            ))
        }
        await store.process(.opencodePromptSubmitted(sessionId: id, cwd: "/tmp/project", prompt: "hi"))
    }

    // The registry tests are `async` on purpose: XCTest invokes synchronous
    // test methods via NSInvocation without a surrounding Swift task, and
    // releasing the @MainActor registry there crashes in
    // swift_task_deinitOnExecutor (isolated-deinit hop with no task context).
    func testRegistryReturnsRegisteredProvider() async throws {
        let registry = QuestionReplyProviderRegistry()
        registry.register(OpencodeQuestionReplyProvider())

        let resolved = try registry.provider(for: makeSession(provider: .opencode))
        XCTAssertTrue(resolved.supportsInlineAnswer)
        XCTAssertEqual(resolved.provider, .opencode)
    }

    func testRegistryThrowsOnMissingProvider() async throws {
        let registry = QuestionReplyProviderRegistry()
        XCTAssertThrowsError(try registry.provider(for: makeSession(provider: .codex))) { error in
            XCTAssertEqual(error as? QuestionReplyError, .unsupportedProvider)
        }
    }

    func testOpencodeSupportsInline() {
        let provider = OpencodeQuestionReplyProvider()
        XCTAssertTrue(provider.supportsInlineAnswer)
        XCTAssertEqual(provider.provider, .opencode)
    }

    /// opencode 2.x capability with formReply=false: the provider must fail
    /// loudly instead of silently dropping a fire-and-forget command.
    func testOpencodeFormReplyFalseThrowsUnsupported() async {
        await SessionStore.shared.resetForTesting()
        await registerOpencodeSession(
            id: "session-2x-no-form",
            capabilities: OpencodeCapabilities(protocolVersion: 2, commandSocketOnly: true, formReply: false)
        )
        let provider = OpencodeQuestionReplyProvider()
        do {
            try await provider.sendAnswer(
                sessionId: "session-2x-no-form", requestId: "form_1",
                questions: [], answers: [["Yes"]]
            )
            XCTFail("formReply=false must throw")
        } catch {
            XCTAssertEqual(error as? QuestionReplyError, .unsupportedProvider)
        }
    }

    /// A capability declaring formReply=true keeps the normal send path.
    func testOpencodeFormReplyTrueDoesNotThrow() async throws {
        await SessionStore.shared.resetForTesting()
        await registerOpencodeSession(
            id: "session-2x-form",
            capabilities: OpencodeCapabilities(protocolVersion: 2, commandSocketOnly: true, formReply: true)
        )
        let provider = OpencodeQuestionReplyProvider()
        try await provider.sendAnswer(
            sessionId: "session-2x-form", requestId: "form_2",
            questions: [], answers: [["Yes"]]
        )
    }

    /// 1.x sessions carry no capability and keep the legacy route unchanged.
    func testOpencodeLegacySessionWithoutCapabilityDoesNotThrow() async throws {
        await SessionStore.shared.resetForTesting()
        await registerOpencodeSession(id: "session-1x-legacy", capabilities: nil)
        let provider = OpencodeQuestionReplyProvider()
        try await provider.sendAnswer(
            sessionId: "session-1x-legacy", requestId: "req_3",
            questions: [], answers: [["Yes"]]
        )
    }
}
