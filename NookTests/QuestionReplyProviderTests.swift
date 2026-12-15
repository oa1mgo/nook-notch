// QuestionReplyProviderTests.swift
// NookTests
//
// Unit tests for the question-reply providers and registry.

import XCTest
@testable import Nook

@MainActor
final class QuestionReplyProviderTests: XCTestCase {
    private func makeSession(provider: SessionProvider) -> SessionState {
        SessionState(
            sessionId: "session-\(provider.rawValue)",
            provider: provider,
            cwd: "/tmp/project"
        )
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
}
