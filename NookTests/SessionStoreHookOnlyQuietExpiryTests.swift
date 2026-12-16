//
//  SessionStoreHookOnlyQuietExpiryTests.swift
//  NookTests
//
//  hook-only provider（MiniMax / Trae / WorkBuddy / Antigravity / Cursor）只有
//  Stop 一个结束信号：那一轮在 app 内部死掉（429 用量上限、用户退出、socket 断）
//  时不会补发 Stop，没有静默兜底会话会永远停在 processing。
//

import XCTest
@testable import Nook

@MainActor
final class SessionStoreHookOnlyQuietExpiryTests: XCTestCase {
    override func tearDown() async throws {
        await SessionStore.shared.resetForTesting()
        try await super.tearDown()
    }

    private func startProcessingSession(
        _ store: SessionStore,
        provider: SessionProvider,
        id: String
    ) async {
        switch provider {
        case .minimax:
            await store.process(.minimaxProcessingStarted(sessionId: id, cwd: "/tmp/proj"))
        case .trae:
            await store.process(.traeProcessingStarted(sessionId: id, cwd: "/tmp/proj"))
        case .workbuddy:
            await store.process(.workbuddyProcessingStarted(sessionId: id, cwd: "/tmp/proj"))
        case .antigravity:
            await store.process(.antigravityProcessingStarted(sessionId: id, cwd: "/tmp/proj", pid: nil))
        case .cursor:
            await store.process(.cursorProcessingStarted(sessionId: id, cwd: "/tmp/proj"))
        case .claude, .codex, .opencode:
            XCTFail("\(provider.rawValue) has its own fallback path")
        }
    }

    /// 每个 hook-only provider 都必须被静默兜底覆盖，不能只修其中一个。
    func testQuietExpiryCoversEveryHookOnlyProvider() async {
        let store = SessionStore.shared
        let providers: [SessionProvider] = [.minimax, .trae, .workbuddy, .antigravity, .cursor]

        for provider in providers {
            await store.resetForTesting()
            let id = "quiet-\(provider.rawValue)"
            await startProcessingSession(store, provider: provider, id: id)
            let started = await store.session(for: id)
            XCTAssertEqual(started?.phase, .processing, "\(provider.rawValue) should be processing")

            await store.setLastActivityForTesting(sessionId: id, secondsAgo: 181)
            await store.recheckAllSessionsForTesting()

            let expired = await store.session(for: id)
            XCTAssertEqual(expired?.phase, .idle, "\(provider.rawValue) must expire after the quiet window")
            XCTAssertNil(expired?.completionNotificationAt, "quiet expiry must not ring a completion")
        }
    }

    /// 阈值严格大于：179s 不回收，181s 回收。
    func testQuietWindowBoundaryIsExclusive() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await startProcessingSession(store, provider: .minimax, id: "mm-boundary")

        await store.setLastActivityForTesting(sessionId: "mm-boundary", secondsAgo: 179)
        await store.recheckAllSessionsForTesting()
        let notYet = await store.session(for: "mm-boundary")
        XCTAssertEqual(notYet?.phase, .processing)

        await store.setLastActivityForTesting(sessionId: "mm-boundary", secondsAgo: 181)
        await store.recheckAllSessionsForTesting()
        let expired = await store.session(for: "mm-boundary")
        XCTAssertEqual(expired?.phase, .idle)
    }

    /// 有工具在跑时不按 180s 回收：hook-only provider 在 Pre/PostToolUse 之间
    /// 没有任何心跳，工具在跑本身就是活性证据，长 build 不能被误判；只在
    /// 1800s 才做最后兜底，并打断残留的 running 工具。
    func testRunningToolGetsLongerQuietWindow() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await startProcessingSession(store, provider: .minimax, id: "mm-tool")
        await store.process(.realtimeChatItemBatch([
            ChatItemUpdate(
                id: "call-1",
                sessionId: "mm-tool",
                block: .toolCall(makeToolCall(id: "call-1", status: .running)),
                ordering: .timestamp(Date()),
                mutation: .insert,
                provider: .minimax
            )
        ]))
        await store.setLastActivityForTesting(sessionId: "mm-tool", secondsAgo: 200)
        await store.recheckAllSessionsForTesting()

        let stillRunning = await store.session(for: "mm-tool")
        XCTAssertEqual(stillRunning?.phase, .processing, "running tool must not expire at 180s")

        await store.setLastActivityForTesting(sessionId: "mm-tool", secondsAgo: 1700)
        await store.recheckAllSessionsForTesting()
        let longBuild = await store.session(for: "mm-tool")
        XCTAssertEqual(longBuild?.phase, .processing, "a 28-min build must still count as alive")

        await store.setLastActivityForTesting(sessionId: "mm-tool", secondsAgo: 1900)
        await store.recheckAllSessionsForTesting()
        let expired = await store.session(for: "mm-tool")
        XCTAssertEqual(expired?.phase, .idle)
        let tool = expired?.chatItems.compactMap { item -> ToolCallItem? in
            if case .toolCall(let t) = item.type { return t }
            return nil
        }.first
        XCTAssertEqual(tool?.status, .interrupted)
    }

    /// 等待用户回答的提示是真实的用户决策点：不自动过期。
    func testWaitingForInputIsNotExpired() async {
        let store = SessionStore.shared
        await store.resetForTesting()
        await startProcessingSession(store, provider: .minimax, id: "mm-wait")
        await store.process(.minimaxWaitingForInput(
            sessionId: "mm-wait",
            cwd: "/tmp/proj",
            meta: PromptMeta(kind: .permission, toolName: "bash")
        ))
        await store.setLastActivityForTesting(sessionId: "mm-wait", secondsAgo: 700)
        await store.recheckAllSessionsForTesting()

        let session = await store.session(for: "mm-wait")
        XCTAssertTrue(session?.phase.isWaitingForInput == true)
    }
}
