//
//  MiniMaxAdapterTests.swift
//  NookTests
//
//  Tests for MiniMax Code hook decoding/classification, ChatItem adaptation,
//  lifecycle reduction, and hooks.json installation.
//

import XCTest
@testable import Nook

final class MiniMaxAdapterTests: XCTestCase {

    // MARK: - Envelope Decoding & Classification

    func testEnvelopeDecodesClaudeCompatibleFields() throws {
        let json = """
        {
          "origin": "minimax",
          "hook_event_name": "PreToolUse",
          "session_id": "mm-session-1",
          "cwd": "/tmp/nook",
          "tool_name": "bash",
          "tool_use_id": "toolu_1",
          "tool_input": { "command": "xcodebuild test" }
        }
        """

        let envelope = try JSONDecoder().decode(MiniMaxHookEnvelope.self, from: Data(json.utf8))
        XCTAssertTrue(envelope.isMiniMaxPayload)
        XCTAssertEqual(envelope.normalizedEventName, "pretooluse")
        XCTAssertEqual(envelope.sessionId, "mm-session-1")
        XCTAssertEqual(envelope.cwd, "/tmp/nook")
        XCTAssertEqual(envelope.toolName, "bash")
        XCTAssertEqual(envelope.resolvedToolUseId, "toolu_1")
        XCTAssertEqual(envelope.inputSummary, "xcodebuild test")
    }

    /// MiniMax payloads share Claude's shape; only the bridge's origin tag
    /// separates them. A Claude-shaped payload must be rejected.
    func testClaudeShapedPayloadWithoutMiniMaxOriginIsRejected() throws {
        let json = """
        {
          "hook_event_name": "Stop",
          "session_id": "claude-1",
          "cwd": "/tmp/nook",
          "last_assistant_message": "done"
        }
        """

        let envelope = try JSONDecoder().decode(MiniMaxHookEnvelope.self, from: Data(json.utf8))
        XCTAssertFalse(envelope.isMiniMaxPayload)
        XCTAssertNil(MiniMaxHookAdapter.adapt(envelope))
        XCTAssertTrue(MiniMaxChatItemAdapter.shared.adaptAndConvert(envelope).chatItemUpdates.isEmpty)
    }

    func testExplicitNonMiniMaxOriginIsRejected() throws {
        let json = """
        {
          "origin": "claude",
          "hook_event_name": "UserPromptSubmit",
          "session_id": "claude-1",
          "cwd": "/tmp/nook",
          "prompt": "hello"
        }
        """

        let envelope = try JSONDecoder().decode(MiniMaxHookEnvelope.self, from: Data(json.utf8))
        XCTAssertFalse(envelope.isMiniMaxPayload)
        XCTAssertNil(MiniMaxHookAdapter.adapt(envelope))
    }

    // MARK: - ChatItem & Hook Adaptation

    func testUserPromptSubmitEmitsStablePromptAndProcessing() throws {
        let json = """
        {
          "origin": "minimax",
          "hook_event_name": "UserPromptSubmit",
          "session_id": "mm-1",
          "cwd": "/tmp/nook",
          "prompt": "Add MiniMax Code support"
        }
        """

        let envelope = try JSONDecoder().decode(MiniMaxHookEnvelope.self, from: Data(json.utf8))
        let result1 = MiniMaxChatItemAdapter.shared.adaptAndConvert(envelope)
        let result2 = MiniMaxChatItemAdapter.shared.adaptAndConvert(envelope)

        XCTAssertEqual(result1.chatItemUpdates.count, 1)
        XCTAssertEqual(result1.chatItemUpdates.first?.id, result2.chatItemUpdates.first?.id)
        XCTAssertEqual(result1.chatItemUpdates.first?.provider, .minimax)
        if case .userPrompt(let prompt) = result1.chatItemUpdates.first?.block {
            XCTAssertEqual(prompt, "Add MiniMax Code support")
        } else {
            XCTFail("Expected userPrompt block")
        }

        if case .processingStarted(let sessionId, let cwd) = result1.passthroughEvents.first {
            XCTAssertEqual(sessionId, "mm-1")
            XCTAssertEqual(cwd, "/tmp/nook")
        } else {
            XCTFail("Expected processingStarted event")
        }
    }

    func testPreToolUseInsertsRunningTool() throws {
        let json = """
        {
          "origin": "minimax",
          "hook_event_name": "PreToolUse",
          "session_id": "mm-tool",
          "cwd": "/tmp/nook",
          "tool_name": "read",
          "tool_input": { "file_path": "/tmp/nook/README.md" }
        }
        """

        let envelope = try JSONDecoder().decode(MiniMaxHookEnvelope.self, from: Data(json.utf8))
        let result = MiniMaxChatItemAdapter.shared.adaptAndConvert(envelope)

        XCTAssertEqual(result.chatItemUpdates.count, 1)
        if case .toolCall(let tool) = result.chatItemUpdates.first?.block {
            XCTAssertEqual(tool.name, "read")
            XCTAssertEqual(tool.status, .running)
            XCTAssertEqual(tool.input["file_path"], "/tmp/nook/README.md")
        } else {
            XCTFail("Expected toolCall block")
        }
    }

    func testPostToolUseMarksToolAsSuccess() throws {
        let json = """
        {
          "origin": "minimax",
          "hook_event_name": "PostToolUse",
          "session_id": "mm-ok",
          "cwd": "/tmp/nook",
          "tool_name": "bash",
          "tool_use_id": "toolu_42",
          "tool_input": { "command": "echo hi" },
          "tool_response": { "output": "hi" }
        }
        """

        let envelope = try JSONDecoder().decode(MiniMaxHookEnvelope.self, from: Data(json.utf8))
        let result = MiniMaxChatItemAdapter.shared.adaptAndConvert(envelope)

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
    }

    func testPermissionRequestWaitsForInput() throws {
        let json = """
        {
          "origin": "minimax",
          "hook_event_name": "PermissionRequest",
          "session_id": "mm-perm",
          "cwd": "/tmp/nook",
          "tool_name": "bash",
          "tool_input": { "command": "rm -rf build" }
        }
        """

        let envelope = try JSONDecoder().decode(MiniMaxHookEnvelope.self, from: Data(json.utf8))
        let result = MiniMaxChatItemAdapter.shared.adaptAndConvert(envelope)

        if case .waitingForInput = result.passthroughEvents.first {
            // Expected.
        } else {
            XCTFail("Expected waitingForInput event")
        }
    }

    func testStopEmitsAssistantMessageAndLifecycle() throws {
        let json = """
        {
          "origin": "minimax",
          "hook_event_name": "Stop",
          "session_id": "mm-stop",
          "cwd": "/tmp/nook",
          "last_assistant_message": "Done. Tests pass."
        }
        """

        let envelope = try JSONDecoder().decode(MiniMaxHookEnvelope.self, from: Data(json.utf8))
        let result = MiniMaxChatItemAdapter.shared.adaptAndConvert(envelope)

        XCTAssertEqual(result.chatItemUpdates.count, 1)
        if case .assistantText(let text) = result.chatItemUpdates.first?.block {
            XCTAssertEqual(text, "Done. Tests pass.")
        } else {
            XCTFail("Expected assistantText block")
        }

        if case .stop(let sessionId, let cwd, let status) = result.passthroughEvents.first {
            XCTAssertEqual(sessionId, "mm-stop")
            XCTAssertEqual(cwd, "/tmp/nook")
            XCTAssertNil(status)
        } else {
            XCTFail("Expected stop event")
        }
    }

    func testSessionEndMapsToEndedStop() throws {
        let json = """
        {
          "origin": "minimax",
          "hook_event_name": "SessionEnd",
          "session_id": "mm-end",
          "cwd": "/tmp/nook",
          "reason": "user_exit"
        }
        """

        let envelope = try JSONDecoder().decode(MiniMaxHookEnvelope.self, from: Data(json.utf8))
        if case .stop(let sessionId, let cwd, let status)? = MiniMaxHookAdapter.adapt(envelope) {
            XCTAssertEqual(sessionId, "mm-end")
            XCTAssertEqual(cwd, "/tmp/nook")
            XCTAssertEqual(status, "ended")
        } else {
            XCTFail("Expected stop event for SessionEnd")
        }
    }

    // MARK: - Lifecycle State Reducer

    func testReducerFinishesDanglingToolsAndSetsCompletionMarker() {
        let runningTool = ChatHistoryItem(
            id: "tool-1",
            type: .toolCall(ToolCallItem(
                name: "bash",
                input: ["command": "swift test"],
                status: .running,
                result: nil,
                structuredResult: nil,
                subagentTools: []
            )),
            timestamp: Date()
        )
        let session = SessionState(
            sessionId: "mm-1",
            provider: .minimax,
            cwd: "/tmp/nook",
            projectName: "nook",
            phase: .processing,
            chatItems: [runningTool]
        )

        let stopped = MiniMaxSessionStateReducer.reduce(
            existingSession: session,
            sessionId: "mm-1",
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

    /// SessionEnd ("ended") finalizes the session without a completion peek.
    func testReducerSessionEndSkipsCompletionMarker() {
        let session = SessionState(
            sessionId: "mm-end",
            provider: .minimax,
            cwd: "/tmp/nook",
            projectName: "nook",
            phase: .processing
        )

        let stopped = MiniMaxSessionStateReducer.reduce(
            existingSession: session,
            sessionId: "mm-end",
            event: .stop(cwd: "/tmp/nook", status: "ended")
        )

        XCTAssertEqual(stopped.session?.phase, .idle)
        XCTAssertNil(stopped.session?.completionNotificationAt)
    }

    func testReducerIgnoresProviderMismatch() {
        let claudeSession = SessionState(
            sessionId: "shared-id",
            provider: .claude,
            cwd: "/tmp/nook",
            projectName: "nook",
            phase: .processing
        )

        let result = MiniMaxSessionStateReducer.reduce(
            existingSession: claudeSession,
            sessionId: "shared-id",
            event: .processingStarted(cwd: "/tmp/nook")
        )
        XCTAssertNil(result.session)
        XCTAssertFalse(result.didCreateSession)
    }

    func testReducerReplacesUnresolvedCwdAndSlashProjectName() {
        let stale = SessionState(
            sessionId: "mm-slash",
            provider: .minimax,
            cwd: "/",
            projectName: "/",
            phase: .processing
        )

        let healed = MiniMaxSessionStateReducer.reduce(
            existingSession: stale,
            sessionId: "mm-slash",
            event: .processingStarted(cwd: "/Users/me/project")
        )

        XCTAssertEqual(healed.session?.cwd, "/Users/me/project")
        XCTAssertEqual(healed.session?.projectName, "project")
    }

    // MARK: - Hook Installer

    private func writeUserSettings(to directory: URL) throws {
        let settings: [String: Any] = [
            "enabled": true,
            "hooks": [
                "SessionStart": [
                    [
                        "hooks": [
                            [
                                "type": "command",
                                "command": "/Users/example/.minimax/hooks/user-hook.sh",
                                "timeout": 10
                            ]
                        ]
                    ]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted])
        try data.write(to: directory.appendingPathComponent("hooks.json"))
    }

    private func makeTempDirectory() throws -> URL {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nook-minimax-installer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        return tempDir
    }

    private func loadSettings(_ directory: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent("hooks.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testHookInstallerPreservesUserHooksAndIsIdempotent() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try writeUserSettings(to: tempDir)

        XCTAssertFalse(MiniMaxHookInstaller.isInstalled(directories: [tempDir]))

        MiniMaxHookInstaller.installIfNeeded(directories: [tempDir])
        XCTAssertTrue(MiniMaxHookInstaller.isInstalled(directories: [tempDir]))

        let bridge = tempDir.appendingPathComponent("hooks/nook-minimax-hook.py")
        XCTAssertTrue(FileManager.default.fileExists(atPath: bridge.path))

        // Reinstalling must not duplicate Nook entries.
        MiniMaxHookInstaller.installIfNeeded(directories: [tempDir])
        XCTAssertTrue(MiniMaxHookInstaller.isInstalled(directories: [tempDir]))

        let json = try loadSettings(tempDir)
        XCTAssertEqual(json["enabled"] as? Bool, true)
        let hooks = try XCTUnwrap(json["hooks"] as? [String: Any])

        for event in ["SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest",
                      "PostToolUse", "SubagentStart", "SubagentStop", "Stop", "SessionEnd"] {
            let entries = try XCTUnwrap(hooks[event] as? [[String: Any]], "Missing MiniMax event \(event)")
            let nookCommands = entries.flatMap { entry -> [String] in
                let handlers = entry["hooks"] as? [[String: Any]] ?? []
                return handlers.compactMap { $0["command"] as? String }
                    .filter { $0.contains("nook-minimax-hook.py") }
            }
            XCTAssertEqual(nookCommands.count, 1, "Nook hook must appear exactly once for \(event)")
        }

        let sessionStartEntries = try XCTUnwrap(hooks["SessionStart"] as? [[String: Any]])
        XCTAssertEqual(sessionStartEntries.count, 2, "User entry + exactly one Nook entry")

        let userHandlers = sessionStartEntries.first?["hooks"] as? [[String: Any]]
        let userCommand = userHandlers?.first?["command"] as? String
        XCTAssertEqual(userCommand, "/Users/example/.minimax/hooks/user-hook.sh")
    }

    func testUninstallRemovesOnlyNookEntries() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try writeUserSettings(to: tempDir)

        MiniMaxHookInstaller.installIfNeeded(directories: [tempDir])
        MiniMaxHookInstaller.uninstall(directories: [tempDir])

        XCTAssertFalse(MiniMaxHookInstaller.isInstalled(directories: [tempDir]))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: tempDir.appendingPathComponent("hooks/nook-minimax-hook.py").path
        ))

        let json = try loadSettings(tempDir)
        let hooks = try XCTUnwrap(json["hooks"] as? [String: Any])

        let sessionStartEntries = try XCTUnwrap(hooks["SessionStart"] as? [[String: Any]])
        XCTAssertEqual(sessionStartEntries.count, 1, "Only the user's entry remains")

        for event in ["UserPromptSubmit", "PreToolUse", "PermissionRequest",
                      "PostToolUse", "SubagentStart", "SubagentStop", "Stop", "SessionEnd"] {
            XCTAssertNil(hooks[event], "Nook-only event \(event) should be removed")
        }
    }
}
