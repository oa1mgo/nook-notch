import XCTest
@testable import Nook

final class PeekStatusResolverTests: XCTestCase {
    // MARK: - describe: reachable phases

    func testDescribeCoversNonToolPhases() {
        let approval = PermissionContext(
            toolUseId: "tool-1",
            toolName: "Bash",
            toolInput: nil,
            receivedAt: fixedDate(0)
        )

        XCTAssertEqual(
            PeekStatusResolver.describe(makeSession(id: "s1", phase: .waitingForApproval(approval))),
            "Waiting for approval"
        )
        XCTAssertEqual(
            PeekStatusResolver.describe(makeSession(id: "s2", phase: .waitingForTerminalApproval(approval))),
            "Waiting for approval"
        )
        XCTAssertEqual(
            PeekStatusResolver.describe(makeSession(id: "s3", phase: .compacting)),
            "Compacting…"
        )
        XCTAssertEqual(
            PeekStatusResolver.describe(makeSession(id: "s4", phase: .processing)),
            "Thinking…"
        )
    }

    // MARK: - describe: tool mapping

    func testDescribeMapsKnownTools() {
        let cases: [(String, String)] = [
            ("Bash", "Running command"),
            ("BashOutput", "Running command"),
            ("Edit", "Editing file"),
            ("Write", "Editing file"),
            ("MultiEdit", "Editing file"),
            ("NotebookEdit", "Editing file"),
            ("Read", "Reading files"),
            ("Grep", "Searching"),
            ("Glob", "Searching"),
            ("Task", "Delegating"),
            ("WebFetch", "Browsing"),
            ("WebSearch", "Browsing")
        ]

        for (toolName, expected) in cases {
            let session = makeSession(
                id: "s",
                tools: [ToolInProgress(id: "t", name: toolName, startTime: fixedDate(1), phase: .running)]
            )
            XCTAssertEqual(PeekStatusResolver.describe(session), expected, "tool \(toolName)")
        }
    }

    func testDescribeFallsBackToTruncatedToolName() {
        let session = makeSession(
            id: "s",
            tools: [ToolInProgress(id: "t", name: "VeryLongToolNameHere", startTime: fixedDate(1), phase: .running)]
        )
        XCTAssertEqual(PeekStatusResolver.describe(session), "Running VeryLongTool")
    }

    func testDescribeUsesMostRecentTool() {
        let session = makeSession(
            id: "s",
            tools: [
                ToolInProgress(id: "old", name: "Read", startTime: fixedDate(1), phase: .running),
                ToolInProgress(id: "new", name: "Edit", startTime: fixedDate(2), phase: .running)
            ]
        )
        XCTAssertEqual(PeekStatusResolver.describe(session), "Editing file")
    }

    func testDescribeMapsLowercaseToolNames() {
        let cases: [(String, String)] = [
            ("bash", "Running command"),
            ("edit", "Editing file"),
            ("read", "Reading files"),
            ("grep", "Searching"),
            ("webfetch", "Browsing")
        ]

        for (toolName, expected) in cases {
            let session = makeSession(
                id: "s",
                tools: [ToolInProgress(id: "t", name: toolName, startTime: fixedDate(1), phase: .running)]
            )
            XCTAssertEqual(PeekStatusResolver.describe(session), expected, "tool \(toolName)")
        }
    }

    // MARK: - liveLabel

    func testLiveLabelKeepsApprovalText() {
        let approval = PermissionContext(
            toolUseId: "tool-1",
            toolName: "bash",
            toolInput: nil,
            receivedAt: fixedDate(0)
        )
        let session = makeSession(
            id: "s",
            phase: .waitingForApproval(approval),
            projectName: "nook"
        )
        XCTAssertEqual(PeekStatusResolver.liveLabel(session), "Waiting for approval")
    }

    func testLiveLabelPrefersSummaryThenFirstPromptThenProjectName() {
        let withSummary = makeSession(id: "s", projectName: "nook", summary: "Fix peek layout")
        XCTAssertEqual(PeekStatusResolver.liveLabel(withSummary), "Fix peek layout")

        let withFirstPrompt = makeSession(
            id: "s",
            projectName: "nook",
            firstUserMessage: "Implement the peek row"
        )
        XCTAssertEqual(PeekStatusResolver.liveLabel(withFirstPrompt), "Implement the peek row")

        let withoutSummary = makeSession(id: "s", projectName: "nook")
        XCTAssertEqual(PeekStatusResolver.liveLabel(withoutSummary), "nook")
    }

    func testLiveLabelFallsBackToStatusWhenTitleIsEmpty() {
        let session = makeSession(
            id: "s",
            tools: [ToolInProgress(id: "t", name: "bash", startTime: fixedDate(1), phase: .running)],
            projectName: ""
        )
        XCTAssertEqual(PeekStatusResolver.liveLabel(session), "Running command")
    }

    // MARK: - activeSessions

    func testActiveSessionsFiltersInactivePhases() {
        let sessions = [
            makeSession(id: "idle", phase: .idle),
            makeSession(id: "waiting", phase: .waitingForInput),
            makeSession(id: "ended", phase: .ended),
            makeSession(id: "processing", phase: .processing)
        ]

        XCTAssertEqual(
            PeekStatusResolver.activeSessions(in: sessions).map(\.sessionId),
            ["processing"]
        )
    }

    func testActiveSessionsPutsApprovalsFirstThenRecentActivity() {
        let approval = PermissionContext(
            toolUseId: "tool-1",
            toolName: "Bash",
            toolInput: nil,
            receivedAt: fixedDate(0)
        )
        let sessions = [
            makeSession(id: "recent", phase: .processing, lastActivity: fixedDate(200)),
            makeSession(id: "approval", phase: .waitingForApproval(approval), lastActivity: fixedDate(10)),
            makeSession(id: "older", phase: .processing, lastActivity: fixedDate(100))
        ]

        XCTAssertEqual(
            PeekStatusResolver.activeSessions(in: sessions).map(\.sessionId),
            ["approval", "recent", "older"]
        )
    }

    func testActiveSessionsTieBreaksByProviderThenStableId() {
        let sessions = [
            makeSession(id: "codex-session", provider: .codex, lastActivity: fixedDate(50)),
            makeSession(id: "claude-b", provider: .claude, lastActivity: fixedDate(50)),
            makeSession(id: "claude-a", provider: .claude, lastActivity: fixedDate(50))
        ]

        XCTAssertEqual(
            PeekStatusResolver.activeSessions(in: sessions).map(\.sessionId),
            ["claude-a", "claude-b", "codex-session"]
        )
    }

    // MARK: - current

    func testCurrentReturnsNilWhenNothingIsActive() {
        XCTAssertNil(PeekStatusResolver.current(in: [], cursor: nil))
        XCTAssertNil(PeekStatusResolver.current(in: [makeSession(id: "idle", phase: .idle)], cursor: nil))
    }

    func testCurrentPrefersCursorAndFallsBackToFirst() {
        let sessions = [
            makeSession(id: "first", phase: .processing, lastActivity: fixedDate(200)),
            makeSession(id: "second", phase: .processing, lastActivity: fixedDate(100))
        ]

        XCTAssertEqual(
            PeekStatusResolver.current(in: sessions, cursor: "second")?.session.sessionId,
            "second"
        )
        XCTAssertEqual(
            PeekStatusResolver.current(in: sessions, cursor: "missing")?.session.sessionId,
            "first"
        )
        XCTAssertEqual(
            PeekStatusResolver.current(in: sessions, cursor: nil)?.session.sessionId,
            "first"
        )
    }

    // MARK: - next

    func testNextStartsOverWhenNothingWasShownYet() {
        let sessions = [
            makeSession(id: "first", phase: .processing, lastActivity: fixedDate(200)),
            makeSession(id: "second", phase: .processing, lastActivity: fixedDate(100))
        ]

        XCTAssertEqual(
            PeekStatusResolver.next(in: sessions, shown: [])?.session.sessionId,
            "first"
        )
        XCTAssertEqual(
            PeekStatusResolver.next(in: sessions, shown: ["stale"])?.session.sessionId,
            "first"
        )
    }

    func testNextSkipsSessionsThatAlreadyHadATurn() {
        let sessions = [
            makeSession(id: "first", phase: .processing, lastActivity: fixedDate(200)),
            makeSession(id: "second", phase: .processing, lastActivity: fixedDate(100))
        ]

        XCTAssertEqual(
            PeekStatusResolver.next(in: sessions, shown: ["first"])?.session.sessionId,
            "second"
        )
        XCTAssertNil(PeekStatusResolver.next(in: sessions, shown: ["first", "second"]))
    }

    /// Regression: `activeSessions` re-sorts by `lastActivity`, so an unseen
    /// session can jump ahead of the one on screen. Rotation must still give it
    /// a turn instead of treating the cursor as the tail and closing.
    func testNextStillFindsUnseenSessionAfterActivityReordersTheList() {
        let sessions = [
            makeSession(id: "b", phase: .processing, lastActivity: fixedDate(300)),
            makeSession(id: "a", phase: .processing, lastActivity: fixedDate(100))
        ]

        XCTAssertEqual(
            PeekStatusResolver.next(in: sessions, shown: ["a"])?.session.sessionId,
            "b"
        )
    }

    func testNextReturnsNilWhenNothingIsActive() {
        XCTAssertNil(PeekStatusResolver.next(in: [], shown: []))
        XCTAssertNil(PeekStatusResolver.next(in: [makeSession(id: "idle", phase: .idle)], shown: []))
    }

    // MARK: - Helpers

    private func makeSession(
        id: String,
        provider: SessionProvider = .claude,
        phase: SessionPhase = .processing,
        lastActivity: Date = Date(),
        tools: [ToolInProgress] = [],
        projectName: String? = nil,
        summary: String? = nil,
        firstUserMessage: String? = nil
    ) -> SessionState {
        let tracker = ToolTracker(inProgress: Dictionary(uniqueKeysWithValues: tools.map { ($0.id, $0) }))
        let conversationInfo = ConversationInfo(
            summary: summary,
            lastMessage: nil,
            lastMessageRole: nil,
            lastToolName: nil,
            firstUserMessage: firstUserMessage,
            lastUserMessageDate: nil
        )
        return SessionState(
            sessionId: id,
            provider: provider,
            cwd: "/tmp/\(id)",
            projectName: projectName,
            phase: phase,
            toolTracker: tracker,
            conversationInfo: conversationInfo,
            lastActivity: lastActivity
        )
    }

    private func fixedDate(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSinceReferenceDate: seconds)
    }
}
