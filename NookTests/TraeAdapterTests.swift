//
//  TraeAdapterTests.swift
//  NookTests
//
//  Tests for Trae hook decoding, ChatItem adaptation, lifecycle reduction,
//  and hooks.json installation.
//

import XCTest
@testable import Nook

final class TraeAdapterTests: XCTestCase {

    // MARK: - Envelope Decoding & Classification

    func testEnvelopeDecodesClaudeCompatibleFields() throws {
        let json = """
        {
          "origin": "trae",
          "hook_event_name": "PreToolUse",
          "session_id": "trae-session-1",
          "cwd": "/tmp/nook",
          "tool_name": "Bash",
          "tool_use_id": "toolu_1",
          "tool_input": { "command": "xcodebuild test" }
        }
        """

        let envelope = try JSONDecoder().decode(TraeHookEnvelope.self, from: Data(json.utf8))
        XCTAssertTrue(envelope.isTraePayload)
        XCTAssertEqual(envelope.normalizedEventName, "pretooluse")
        XCTAssertEqual(envelope.sessionId, "trae-session-1")
        XCTAssertEqual(envelope.cwd, "/tmp/nook")
        XCTAssertEqual(envelope.toolName, "Bash")
        XCTAssertEqual(envelope.resolvedToolUseId, "toolu_1")
        XCTAssertEqual(envelope.inputSummary, "xcodebuild test")
    }

    func testNonTraePayloadIsRejected() throws {
        let json = """
        {
          "hook_event_name": "Stop",
          "session_id": "claude-1",
          "cwd": "/tmp/nook"
        }
        """

        let envelope = try JSONDecoder().decode(TraeHookEnvelope.self, from: Data(json.utf8))
        XCTAssertFalse(envelope.isTraePayload)
        XCTAssertNil(TraeHookAdapter.adapt(envelope))
    }

    /// Trae asks user questions through a Notification (no PreToolUse fires),
    /// with `notification_type == "ask_user_question"`. Captured from a real run.
    func testAskUserQuestionNotificationEmitsWaitingForInput() throws {
        let json = """
        {
          "origin": "trae",
          "hook_event_name": "Notification",
          "notification_type": "ask_user_question",
          "message": "Agent is waiting for your answer",
          "session_id": "trae-1",
          "cwd": "/tmp/nook"
        }
        """

        let envelope = try JSONDecoder().decode(TraeHookEnvelope.self, from: Data(json.utf8))
        let event = try XCTUnwrap(TraeHookAdapter.adapt(envelope), "ask_user_question must not be dropped")
        if case .waitingForInput(let sessionId, let cwd, let meta) = event {
            XCTAssertEqual(sessionId, "trae-1")
            XCTAssertEqual(cwd, "/tmp/nook")
            XCTAssertEqual(meta.kind, .question)
        } else {
            XCTFail("Expected waitingForInput, got \(event)")
        }
    }

    func testIdlePromptNotificationIsIgnored() throws {
        let json = """
        {
          "origin": "trae",
          "hook_event_name": "Notification",
          "notification_type": "idle_prompt",
          "message": "Agent has completed the task",
          "session_id": "trae-1",
          "cwd": "/tmp/nook"
        }
        """

        let envelope = try JSONDecoder().decode(TraeHookEnvelope.self, from: Data(json.utf8))
        XCTAssertNil(TraeHookAdapter.adapt(envelope), "Stop already covers completion")
    }

    // MARK: - ChatItem & Hook Adaptation

    func testUserPromptSubmitEmitsStablePromptAndProcessing() throws {
        let json = """
        {
          "origin": "trae",
          "hook_event_name": "UserPromptSubmit",
          "session_id": "trae-1",
          "cwd": "/tmp/nook",
          "prompt": "Add Trae support"
        }
        """

        let envelope = try JSONDecoder().decode(TraeHookEnvelope.self, from: Data(json.utf8))
        let result1 = TraeChatItemAdapter.shared.adaptAndConvert(envelope)
        let result2 = TraeChatItemAdapter.shared.adaptAndConvert(envelope)

        XCTAssertEqual(result1.chatItemUpdates.count, 1)
        XCTAssertEqual(result1.chatItemUpdates.first?.id, result2.chatItemUpdates.first?.id)
        XCTAssertEqual(result1.chatItemUpdates.first?.provider, .trae)
        if case .userPrompt(let prompt) = result1.chatItemUpdates.first?.block {
            XCTAssertEqual(prompt, "Add Trae support")
        } else {
            XCTFail("Expected userPrompt block")
        }

        XCTAssertEqual(result1.passthroughEvents.count, 1)
        if case .processingStarted(let sessionId, let cwd) = result1.passthroughEvents.first {
            XCTAssertEqual(sessionId, "trae-1")
            XCTAssertEqual(cwd, "/tmp/nook")
        } else {
            XCTFail("Expected processingStarted event")
        }
    }

    func testPreToolUseInsertsRunningTool() throws {
        let json = """
        {
          "origin": "trae",
          "hook_event_name": "PreToolUse",
          "session_id": "trae-tool",
          "cwd": "/tmp/nook",
          "tool_name": "Read",
          "tool_input": { "file_path": "/tmp/nook/README.md" }
        }
        """

        let envelope = try JSONDecoder().decode(TraeHookEnvelope.self, from: Data(json.utf8))
        let result = TraeChatItemAdapter.shared.adaptAndConvert(envelope)

        XCTAssertEqual(result.chatItemUpdates.count, 1)
        if case .toolCall(let tool) = result.chatItemUpdates.first?.block {
            XCTAssertEqual(tool.name, "Read")
            XCTAssertEqual(tool.status, .running)
            XCTAssertEqual(tool.input["file_path"], "/tmp/nook/README.md")
        } else {
            XCTFail("Expected toolCall block")
        }
    }

    func testPostToolUseErrorMarksToolAsError() throws {
        let json = """
        {
          "origin": "trae",
          "hook_event_name": "PostToolUse",
          "session_id": "trae-err",
          "cwd": "/tmp/nook",
          "tool_name": "Bash",
          "tool_use_id": "toolu_99",
          "tool_input": { "command": "false" },
          "error": "exit status 1"
        }
        """

        let envelope = try JSONDecoder().decode(TraeHookEnvelope.self, from: Data(json.utf8))
        let result = TraeChatItemAdapter.shared.adaptAndConvert(envelope)

        XCTAssertEqual(result.chatItemUpdates.count, 2)
        let statusUpdate = try XCTUnwrap(result.chatItemUpdates.last)
        XCTAssertEqual(statusUpdate.mutation, .updateStatus)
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
    }

    func testStopEmitsAssistantMessageAndLifecycle() throws {
        let json = """
        {
          "origin": "trae",
          "hook_event_name": "Stop",
          "session_id": "trae-stop",
          "cwd": "/tmp/nook",
          "last_assistant_message": "Done. Tests pass."
        }
        """

        let envelope = try JSONDecoder().decode(TraeHookEnvelope.self, from: Data(json.utf8))
        let result = TraeChatItemAdapter.shared.adaptAndConvert(envelope)

        XCTAssertEqual(result.chatItemUpdates.count, 1)
        if case .assistantText(let text) = result.chatItemUpdates.first?.block {
            XCTAssertEqual(text, "Done. Tests pass.")
        } else {
            XCTFail("Expected assistantText block")
        }

        if case .stop(let sessionId, let cwd, _) = result.passthroughEvents.first {
            XCTAssertEqual(sessionId, "trae-stop")
            XCTAssertEqual(cwd, "/tmp/nook")
        } else {
            XCTFail("Expected stop event")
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
            sessionId: "trae-1",
            provider: .trae,
            cwd: "/tmp/nook",
            projectName: "nook",
            phase: .processing,
            chatItems: [runningTool]
        )

        let stopped = TraeSessionStateReducer.reduce(
            existingSession: session,
            sessionId: "trae-1",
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

    func testReducerIgnoresProviderMismatch() {
        let claudeSession = SessionState(
            sessionId: "shared-id",
            provider: .claude,
            cwd: "/tmp/nook",
            projectName: "nook",
            phase: .processing
        )

        let result = TraeSessionStateReducer.reduce(
            existingSession: claudeSession,
            sessionId: "shared-id",
            event: .processingStarted(cwd: "/tmp/nook")
        )
        XCTAssertNil(result.session)
        XCTAssertFalse(result.didCreateSession)
    }

    // MARK: - Hook Installer

    func testHookInstallerInstallsAndUninstallsPreservingUserHooks() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nook-trae-installer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let hooksFile = tempDir.appendingPathComponent("hooks.json")
        let existingUserHooks: [String: Any] = [
            "version": 1,
            "hooks": [
                "PostToolUse": [
                    [
                        "matcher": "Write",
                        "hooks": [["type": "command", "command": "./lint.sh"]]
                    ]
                ]
            ]
        ]
        let existingData = try JSONSerialization.data(withJSONObject: existingUserHooks, options: [.prettyPrinted])
        try existingData.write(to: hooksFile)

        XCTAssertFalse(TraeHookInstaller.isInstalled(directories: [tempDir]))

        TraeHookInstaller.installIfNeeded(directories: [tempDir])
        XCTAssertTrue(TraeHookInstaller.isInstalled(directories: [tempDir]))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: tempDir.appendingPathComponent("hooks/nook-trae-hook.py").path
        ))

        let installedJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: hooksFile)) as? [String: Any]
        )
        let hooks = try XCTUnwrap(installedJSON["hooks"] as? [String: Any])

        for event in ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop", "Notification"] {
            XCTAssertNotNil(hooks[event] as? [[String: Any]], "Missing Trae event \(event)")
        }

        let postToolGroups = try XCTUnwrap(hooks["PostToolUse"] as? [[String: Any]])
        XCTAssertEqual(postToolGroups.first?["matcher"] as? String, "Write", "User group must be preserved")
        XCTAssertEqual(postToolGroups.last?["matcher"] as? String, ".*", "Nook group must be appended")
        let nookHandlers = try XCTUnwrap(postToolGroups.last?["hooks"] as? [[String: Any]])
        XCTAssertTrue((nookHandlers.first?["command"] as? String ?? "").contains("nook-trae-hook.py"))

        TraeHookInstaller.uninstall(directories: [tempDir])
        XCTAssertFalse(TraeHookInstaller.isInstalled(directories: [tempDir]))

        let afterUninstallJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: hooksFile)) as? [String: Any]
        )
        let remainingHooks = try XCTUnwrap(afterUninstallJSON["hooks"] as? [String: Any])
        XCTAssertNil(remainingHooks["SessionStart"])
        XCTAssertNotNil(remainingHooks["PostToolUse"], "User hook group must survive uninstall")
    }
}
