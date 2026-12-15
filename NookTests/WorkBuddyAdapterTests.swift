//
//  WorkBuddyAdapterTests.swift
//  NookTests
//
//  Tests for WorkBuddy hook decoding/classification, ChatItem adaptation,
//  lifecycle reduction, and settings.json hook installation.
//

import XCTest
@testable import Nook

final class WorkBuddyAdapterTests: XCTestCase {

    // MARK: - Envelope Decoding & Classification

    func testEnvelopeDecodesClaudeCompatibleFields() throws {
        let json = """
        {
          "origin": "workbuddy",
          "hook_event_name": "PreToolUse",
          "session_id": "wb-session-1",
          "cwd": "/tmp/nook",
          "tool_name": "Bash",
          "tool_use_id": "toolu_1",
          "tool_input": { "command": "xcodebuild test" }
        }
        """

        let envelope = try JSONDecoder().decode(WorkBuddyHookEnvelope.self, from: Data(json.utf8))
        XCTAssertTrue(envelope.isWorkBuddyPayload)
        XCTAssertEqual(envelope.normalizedEventName, "pretooluse")
        XCTAssertEqual(envelope.sessionId, "wb-session-1")
        XCTAssertEqual(envelope.cwd, "/tmp/nook")
        XCTAssertEqual(envelope.toolName, "Bash")
        XCTAssertEqual(envelope.resolvedToolUseId, "toolu_1")
        XCTAssertEqual(envelope.inputSummary, "xcodebuild test")
    }

    /// WorkBuddy's payload shape is identical to Claude's; only the bridge's
    /// origin tag separates them. A Claude-shaped payload must be rejected.
    func testClaudeShapedPayloadWithoutWorkBuddyOriginIsRejected() throws {
        let json = """
        {
          "hook_event_name": "Stop",
          "session_id": "claude-1",
          "cwd": "/tmp/nook",
          "last_assistant_message": "done"
        }
        """

        let envelope = try JSONDecoder().decode(WorkBuddyHookEnvelope.self, from: Data(json.utf8))
        XCTAssertFalse(envelope.isWorkBuddyPayload)
        XCTAssertNil(WorkBuddyHookAdapter.adapt(envelope))
        XCTAssertTrue(WorkBuddyChatItemAdapter.shared.adaptAndConvert(envelope).chatItemUpdates.isEmpty)
    }

    func testExplicitNonWorkBuddyOriginIsRejected() throws {
        let json = """
        {
          "origin": "claude",
          "hook_event_name": "UserPromptSubmit",
          "session_id": "claude-1",
          "cwd": "/tmp/nook",
          "prompt": "hello"
        }
        """

        let envelope = try JSONDecoder().decode(WorkBuddyHookEnvelope.self, from: Data(json.utf8))
        XCTAssertFalse(envelope.isWorkBuddyPayload)
        XCTAssertNil(WorkBuddyHookAdapter.adapt(envelope))
    }

    /// WorkBuddy asks for tool approval through PermissionRequest (captured
    /// 2026-12-09 with a delete confirmation dialog). It must surface as
    /// waiting for the user.
    func testPermissionRequestEmitsWaitingForInput() throws {
        let json = """
        {
          "origin": "workbuddy",
          "hook_event_name": "PermissionRequest",
          "session_id": "wb-permission",
          "cwd": "/tmp/nook",
          "tool_name": "Bash",
          "tool_input": { "command": "rm -rf /tmp/x" }
        }
        """

        let envelope = try JSONDecoder().decode(WorkBuddyHookEnvelope.self, from: Data(json.utf8))
        let event = try XCTUnwrap(WorkBuddyHookAdapter.adapt(envelope))
        if case .waitingForInput(let sessionId, _, let meta) = event {
            XCTAssertEqual(sessionId, "wb-permission")
            XCTAssertEqual(meta.kind, .permission)
            XCTAssertEqual(meta.toolName, "Bash")
        } else {
            XCTFail("Expected waitingForInput, got \(event)")
        }
    }

    // MARK: - ChatItem & Hook Adaptation

    func testUserPromptSubmitEmitsStablePromptAndProcessing() throws {
        let json = """
        {
          "origin": "workbuddy",
          "hook_event_name": "UserPromptSubmit",
          "session_id": "wb-1",
          "cwd": "/tmp/nook",
          "prompt": "Add WorkBuddy support"
        }
        """

        let envelope = try JSONDecoder().decode(WorkBuddyHookEnvelope.self, from: Data(json.utf8))
        let result1 = WorkBuddyChatItemAdapter.shared.adaptAndConvert(envelope)
        let result2 = WorkBuddyChatItemAdapter.shared.adaptAndConvert(envelope)

        XCTAssertEqual(result1.chatItemUpdates.count, 1)
        XCTAssertEqual(result1.chatItemUpdates.first?.id, result2.chatItemUpdates.first?.id)
        XCTAssertEqual(result1.chatItemUpdates.first?.provider, .workbuddy)
        if case .userPrompt(let prompt) = result1.chatItemUpdates.first?.block {
            XCTAssertEqual(prompt, "Add WorkBuddy support")
        } else {
            XCTFail("Expected userPrompt block")
        }

        XCTAssertEqual(result1.passthroughEvents.count, 1)
        if case .processingStarted(let sessionId, let cwd) = result1.passthroughEvents.first {
            XCTAssertEqual(sessionId, "wb-1")
            XCTAssertEqual(cwd, "/tmp/nook")
        } else {
            XCTFail("Expected processingStarted event")
        }
    }

    func testPreToolUseInsertsRunningTool() throws {
        let json = """
        {
          "origin": "workbuddy",
          "hook_event_name": "PreToolUse",
          "session_id": "wb-tool",
          "cwd": "/tmp/nook",
          "tool_name": "Read",
          "tool_input": { "file_path": "/tmp/nook/README.md" }
        }
        """

        let envelope = try JSONDecoder().decode(WorkBuddyHookEnvelope.self, from: Data(json.utf8))
        let result = WorkBuddyChatItemAdapter.shared.adaptAndConvert(envelope)

        XCTAssertEqual(result.chatItemUpdates.count, 1)
        if case .toolCall(let tool) = result.chatItemUpdates.first?.block {
            XCTAssertEqual(tool.name, "Read")
            XCTAssertEqual(tool.status, .running)
            XCTAssertEqual(tool.input["file_path"], "/tmp/nook/README.md")
        } else {
            XCTFail("Expected toolCall block")
        }
    }

    func testPostToolUseMarksToolAsSuccess() throws {
        let json = """
        {
          "origin": "workbuddy",
          "hook_event_name": "PostToolUse",
          "session_id": "wb-ok",
          "cwd": "/tmp/nook",
          "tool_name": "Bash",
          "tool_use_id": "toolu_42",
          "tool_input": { "command": "echo hi" },
          "tool_response": { "output": "hi" }
        }
        """

        let envelope = try JSONDecoder().decode(WorkBuddyHookEnvelope.self, from: Data(json.utf8))
        let result = WorkBuddyChatItemAdapter.shared.adaptAndConvert(envelope)

        XCTAssertEqual(result.chatItemUpdates.count, 2)
        let statusUpdate = try XCTUnwrap(result.chatItemUpdates.last)
        XCTAssertEqual(statusUpdate.mutation, .updateStatus)
        XCTAssertFalse(statusUpdate.isError)
        if case .toolCall(let tool) = statusUpdate.block {
            XCTAssertEqual(tool.status, .success)
            XCTAssertEqual(tool.result, "hi")
        } else {
            XCTFail("Expected toolCall block")
        }

        if case .processingStarted = result.passthroughEvents.first {
            // PostToolUse keeps the session processing.
        } else {
            XCTFail("Expected processingStarted event")
        }
    }

    func testPostToolUseFailureMarksToolErrorAndStopsWithErrorStatus() throws {
        let json = """
        {
          "origin": "workbuddy",
          "hook_event_name": "PostToolUseFailure",
          "session_id": "wb-fail",
          "cwd": "/tmp/nook",
          "tool_name": "Bash",
          "tool_use_id": "toolu_7",
          "tool_input": { "command": "false" },
          "tool_response": { "error": "exit status 1" }
        }
        """

        let envelope = try JSONDecoder().decode(WorkBuddyHookEnvelope.self, from: Data(json.utf8))
        let result = WorkBuddyChatItemAdapter.shared.adaptAndConvert(envelope)

        XCTAssertEqual(result.chatItemUpdates.count, 2)
        let statusUpdate = try XCTUnwrap(result.chatItemUpdates.last)
        XCTAssertTrue(statusUpdate.isError)
        if case .toolCall(let tool) = statusUpdate.block {
            XCTAssertEqual(tool.status, .error)
            XCTAssertEqual(tool.result, "exit status 1")
        } else {
            XCTFail("Expected toolCall block")
        }

        var items: [ChatHistoryItem] = []
        var orderings: [String: BlockOrdering] = [:]
        ChatItemUpdateReducer.applyBatch(result.chatItemUpdates, items: &items, orderings: &orderings)
        XCTAssertEqual(items.count, 1)

        if case .stop(let sessionId, let cwd, let status) = result.passthroughEvents.first {
            XCTAssertEqual(sessionId, "wb-fail")
            XCTAssertEqual(cwd, "/tmp/nook")
            XCTAssertEqual(status, "error")
        } else {
            XCTFail("Expected stop event with error status")
        }
    }

    func testStopEmitsAssistantMessageAndLifecycle() throws {
        let json = """
        {
          "origin": "workbuddy",
          "hook_event_name": "Stop",
          "session_id": "wb-stop",
          "cwd": "/tmp/nook",
          "last_assistant_message": "Done. Tests pass."
        }
        """

        let envelope = try JSONDecoder().decode(WorkBuddyHookEnvelope.self, from: Data(json.utf8))
        let result = WorkBuddyChatItemAdapter.shared.adaptAndConvert(envelope)

        XCTAssertEqual(result.chatItemUpdates.count, 1)
        if case .assistantText(let text) = result.chatItemUpdates.first?.block {
            XCTAssertEqual(text, "Done. Tests pass.")
        } else {
            XCTFail("Expected assistantText block")
        }

        if case .stop(let sessionId, let cwd, let status) = result.passthroughEvents.first {
            XCTAssertEqual(sessionId, "wb-stop")
            XCTAssertEqual(cwd, "/tmp/nook")
            XCTAssertNil(status)
        } else {
            XCTFail("Expected stop event")
        }
    }

    func testPreToolUseAskUserQuestionWaitsForInput() throws {
        let json = """
        {
          "origin": "workbuddy",
          "hook_event_name": "PreToolUse",
          "session_id": "wb-question",
          "cwd": "/tmp/nook",
          "tool_name": "AskUserQuestion",
          "tool_input": { "questions": [] }
        }
        """

        let envelope = try JSONDecoder().decode(WorkBuddyHookEnvelope.self, from: Data(json.utf8))
        let result = WorkBuddyChatItemAdapter.shared.adaptAndConvert(envelope)

        if case .waitingForInput = result.passthroughEvents.first {
            // Expected.
        } else {
            XCTFail("Expected waitingForInput event")
        }
    }

    // MARK: - Lifecycle State Reducer

    func testReducerFinishesDanglingToolsAndSetsCompletionMarker() {
        let runningTool = ChatHistoryItem(
            id: "tool-1",
            type: .toolCall(ToolCallItem(
                name: "Bash",
                input: ["command": "swift test"],
                status: .running,
                result: nil,
                structuredResult: nil,
                subagentTools: []
            )),
            timestamp: Date()
        )
        let session = SessionState(
            sessionId: "wb-1",
            provider: .workbuddy,
            cwd: "/tmp/nook",
            projectName: "nook",
            phase: .processing,
            chatItems: [runningTool]
        )

        let stopped = WorkBuddySessionStateReducer.reduce(
            existingSession: session,
            sessionId: "wb-1",
            event: .stop(cwd: "/tmp/nook", status: nil)
        )

        XCTAssertEqual(stopped.session?.phase, .idle)
        XCTAssertNotNil(stopped.session?.completionNotificationAt)
        if case .toolCall(let tool) = stopped.session?.chatItems.first?.type {
            XCTAssertEqual(tool.status, .success)
        } else {
            XCTFail("Expected toolCall item")
        }
    }

    func testReducerErrorStopSkipsCompletionMarkerAndFinishesToolsAsError() {
        let runningTool = ChatHistoryItem(
            id: "tool-1",
            type: .toolCall(ToolCallItem(
                name: "Bash",
                input: ["command": "false"],
                status: .running,
                result: nil,
                structuredResult: nil,
                subagentTools: []
            )),
            timestamp: Date()
        )
        let session = SessionState(
            sessionId: "wb-err",
            provider: .workbuddy,
            cwd: "/tmp/nook",
            projectName: "nook",
            phase: .processing,
            chatItems: [runningTool]
        )

        let stopped = WorkBuddySessionStateReducer.reduce(
            existingSession: session,
            sessionId: "wb-err",
            event: .stop(cwd: "/tmp/nook", status: "error")
        )

        XCTAssertEqual(stopped.session?.phase, .idle)
        XCTAssertNil(stopped.session?.completionNotificationAt)
        if case .toolCall(let tool) = stopped.session?.chatItems.first?.type {
            XCTAssertEqual(tool.status, .error)
        } else {
            XCTFail("Expected toolCall item")
        }
    }

    func testReducerIgnoresProviderMismatch() {
        let claudeSession = SessionState(
            sessionId: "shared-id",
            provider: .claude,
            cwd: "/tmp/nook",
            projectName: "nook",
            phase: .processing
        )

        let result = WorkBuddySessionStateReducer.reduce(
            existingSession: claudeSession,
            sessionId: "shared-id",
            event: .processingStarted(cwd: "/tmp/nook")
        )
        XCTAssertNil(result.session)
        XCTAssertFalse(result.didCreateSession)
    }

    func testReducerReplacesUnresolvedCwdAndSlashProjectName() {
        // Regression: SessionStart(source=resume) has no cwd, so the session
        // used to be created with cwd "/" and projected as a bare "/" in the
        // completion peek. A later event that carries the real cwd must heal it.
        let stale = SessionState(
            sessionId: "wb-slash",
            provider: .workbuddy,
            cwd: "/",
            projectName: "/",
            phase: .processing
        )

        let healed = WorkBuddySessionStateReducer.reduce(
            existingSession: stale,
            sessionId: "wb-slash",
            event: .processingStarted(cwd: "/Users/me/project")
        )

        XCTAssertEqual(healed.session?.cwd, "/Users/me/project")
        XCTAssertEqual(healed.session?.projectName, "project")
    }

    func testReducerCwdRepairPreservesPromptMetaAndQuestionContext() {
        // Regression: rebuilding SessionState to heal the cwd used to drop
        // per-session waiting metadata, so the repaired row lost its
        // question/permission affordance.
        let context = AskUserQuestionContext(
            sessionId: "wb-heal",
            toolUseId: "tool-1",
            questions: [],
            requestId: nil,
            provider: .workbuddy
        )
        let stale = SessionState(
            sessionId: "wb-heal",
            provider: .workbuddy,
            cwd: "/",
            projectName: "/",
            phase: .waitingForInput,
            promptMeta: PromptMeta(kind: .question, toolName: "AskUserQuestion"),
            pendingQuestionContext: context
        )

        let healed = WorkBuddySessionStateReducer.reduce(
            existingSession: stale,
            sessionId: "wb-heal",
            event: .waitingForInput(
                cwd: "/Users/me/project",
                meta: PromptMeta(kind: .question, toolName: "AskUserQuestion")
            )
        )

        XCTAssertEqual(healed.session?.cwd, "/Users/me/project")
        XCTAssertEqual(healed.session?.promptMeta, PromptMeta(kind: .question, toolName: "AskUserQuestion"))
        XCTAssertEqual(healed.session?.pendingQuestionContext, context)
    }

    // MARK: - Hook Installer

    /// The user's real `~/.workbuddy/settings.json` hook entry must survive
    /// install/uninstall untouched.
    private func writeUserSettings(to directory: URL) throws {
        let settings: [String: Any] = [
            "hooks": [
                "SessionStart": [
                    [
                        "hooks": [
                            [
                                "type": "command",
                                "command": "/Users/example/.workbuddy/hooks/sync-agents-skills.sh",
                                "timeout": 15
                            ]
                        ]
                    ]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted])
        try data.write(to: directory.appendingPathComponent("settings.json"))
    }

    private func makeTempDirectory() throws -> URL {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nook-workbuddy-installer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        return tempDir
    }

    private func loadSettings(_ directory: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent("settings.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testHookInstallerPreservesUserHooksAndIsIdempotent() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try writeUserSettings(to: tempDir)

        XCTAssertFalse(WorkBuddyHookInstaller.isInstalled(directories: [tempDir]))

        WorkBuddyHookInstaller.installIfNeeded(directories: [tempDir])
        XCTAssertTrue(WorkBuddyHookInstaller.isInstalled(directories: [tempDir]))

        let bridge = tempDir.appendingPathComponent("hooks/nook-workbuddy-hook.py")
        XCTAssertTrue(FileManager.default.fileExists(atPath: bridge.path))

        // Reinstalling must not duplicate Nook entries.
        WorkBuddyHookInstaller.installIfNeeded(directories: [tempDir])
        XCTAssertTrue(WorkBuddyHookInstaller.isInstalled(directories: [tempDir]))

        let json = try loadSettings(tempDir)
        let hooks = try XCTUnwrap(json["hooks"] as? [String: Any])

        for event in ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "Stop", "Notification"] {
            let entries = try XCTUnwrap(hooks[event] as? [[String: Any]], "Missing WorkBuddy event \(event)")
            let nookCommands = entries.compactMap { entry -> String? in
                let handlers = entry["hooks"] as? [[String: Any]] ?? []
                return handlers.compactMap { $0["command"] as? String }
                    .first(where: { $0.contains("nook-workbuddy-hook.py") })
            }
            XCTAssertEqual(nookCommands.count, 1, "Nook hook must appear exactly once for \(event)")
        }

        let sessionStartEntries = try XCTUnwrap(hooks["SessionStart"] as? [[String: Any]])
        XCTAssertEqual(sessionStartEntries.count, 2, "User entry + exactly one Nook entry")

        let userHandlers = sessionStartEntries.first?["hooks"] as? [[String: Any]]
        let userCommand = userHandlers?.first?["command"] as? String
        XCTAssertEqual(userCommand, "/Users/example/.workbuddy/hooks/sync-agents-skills.sh")
        XCTAssertNotNil(sessionStartEntries.first?["hooks"], "User entry must be preserved verbatim")
    }

    func testUninstallRemovesOnlyNookEntries() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try writeUserSettings(to: tempDir)

        WorkBuddyHookInstaller.installIfNeeded(directories: [tempDir])
        WorkBuddyHookInstaller.uninstall(directories: [tempDir])

        XCTAssertFalse(WorkBuddyHookInstaller.isInstalled(directories: [tempDir]))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: tempDir.appendingPathComponent("hooks/nook-workbuddy-hook.py").path
        ))

        let json = try loadSettings(tempDir)
        let hooks = try XCTUnwrap(json["hooks"] as? [String: Any])

        let sessionStartEntries = try XCTUnwrap(hooks["SessionStart"] as? [[String: Any]])
        XCTAssertEqual(sessionStartEntries.count, 1, "Only the user's entry remains")
        let userHandlers = sessionStartEntries.first?["hooks"] as? [[String: Any]]
        let userCommand = userHandlers?.first?["command"] as? String
        XCTAssertEqual(userCommand, "/Users/example/.workbuddy/hooks/sync-agents-skills.sh")

        for event in ["UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "Stop", "Notification"] {
            XCTAssertNil(hooks[event], "Nook-only event \(event) should be removed")
        }
    }
}
