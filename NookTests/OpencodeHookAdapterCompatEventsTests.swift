//  OpencodeHookAdapterCompatEventsTests.swift
//  Nook
//
//  Spec: docs/specs/2026-06-17-opencode-v1.17-compatibility-matrix.md §4.1
//
//  The opencode 2.x vocabulary was renamed wholesale, so the plugin
//  translates it and emits four compat events for what the 1.x surface
//  cannot express: capabilities, a failed execution, an interrupted
//  execution, and a genuine session removal.

import XCTest
@testable import Nook

@MainActor
final class OpencodeHookAdapterCompatEventsTests: XCTestCase {

    // MARK: - capabilities

    func testCapabilitiesEventProducesCapabilitiesReceived() {
        let sessionId = "ses_cap_\(UUID().uuidString)"
        let envelope = OpencodeHookEnvelope(
            origin: "opencode",
            type: "opencode.capabilities",
            properties: [
                "sessionID": AnyCodable(sessionId),
                "cwd": AnyCodable("/tmp/cap-project"),
                "pid": AnyCodable(4242),
                "protocol": AnyCodable(2),
                "commandSocketOnly": AnyCodable(true),
                "formReply": AnyCodable(true),
            ]
        )
        let events = OpencodeHookAdapter.adapt(envelope)
        guard let match = events.first(where: { event in
            if case .capabilitiesReceived = event { return true }
            return false
        }) else {
            return XCTFail("opencode.capabilities should emit .capabilitiesReceived, got \(events)")
        }
        if case .capabilitiesReceived(let sid, let cwd, let pid, let protocolVersion, let commandSocketOnly, let formReply) = match {
            XCTAssertEqual(sid, sessionId)
            XCTAssertEqual(cwd, "/tmp/cap-project")
            XCTAssertEqual(pid, 4242)
            XCTAssertEqual(protocolVersion, 2)
            XCTAssertTrue(commandSocketOnly)
            XCTAssertTrue(formReply)
        }
    }

    /// The capability arrives before the session is registered, so the cwd
    /// must come from the payload — the adapter's session map does not know
    /// the session yet.
    func testCapabilitiesEventUsesPayloadCwdForUnknownSession() {
        let sessionId = "ses_cap_unknown_\(UUID().uuidString)"
        let envelope = OpencodeHookEnvelope(
            origin: "opencode",
            type: "opencode.capabilities",
            properties: [
                "sessionID": AnyCodable(sessionId),
                "cwd": AnyCodable("/tmp/never-seen-before"),
                "protocol": AnyCodable(2),
                "commandSocketOnly": AnyCodable(true),
                "formReply": AnyCodable(true),
            ]
        )
        let events = OpencodeHookAdapter.adapt(envelope)
        XCTAssertTrue(events.contains { event in
            if case .capabilitiesReceived(_, let cwd, _, _, _, _) = event {
                return cwd == "/tmp/never-seen-before"
            }
            return false
        }, "cwd must come from the payload when the session is unknown")
    }

    // MARK: - execution failed

    func testExecutionFailedProducesFailureEventWithErrorPayload() {
        let sessionId = "ses_fail_\(UUID().uuidString)"
        let envelope = OpencodeHookEnvelope(
            origin: "opencode",
            type: "opencode.execution.failed",
            properties: [
                "sessionID": AnyCodable(sessionId),
                "cwd": AnyCodable("/tmp/fail-project"),
                "error": AnyCodable([
                    "type": "provider.no-route",
                    "message": "no route for model",
                ] as [String: Any]),
            ]
        )
        let events = OpencodeHookAdapter.adapt(envelope)
        guard let match = events.first(where: { event in
            if case .executionFailed = event { return true }
            return false
        }) else {
            return XCTFail("opencode.execution.failed should emit .executionFailed, got \(events)")
        }
        if case .executionFailed(let sid, _, let error) = match {
            XCTAssertEqual(sid, sessionId)
            XCTAssertEqual(error.type, "provider.no-route")
            XCTAssertEqual(error.message, "no route for model")
            XCTAssertNil(error.status)
            XCTAssertNil(error.retryAfterMs)
        }
    }

    /// A numeric status may arrive as an Int, a Double or a string — all
    /// three must be read as the same integer.
    func testExecutionFailedReadsNumericStatusInAnyShape() {
        for (raw, expected) in [(AnyCodable(503), 503), (AnyCodable(503.0), 503), (AnyCodable("503"), 503)] {
            let sessionId = "ses_fail_num_\(UUID().uuidString)"
            let envelope = OpencodeHookEnvelope(
                origin: "opencode",
                type: "opencode.execution.failed",
                properties: [
                    "sessionID": AnyCodable(sessionId),
                    "error": AnyCodable([
                        "type": "http",
                        "message": "boom",
                        "status": raw.value,
                    ] as [String: Any]),
                ]
            )
            let events = OpencodeHookAdapter.adapt(envelope)
            XCTAssertTrue(events.contains { event in
                if case .executionFailed(_, _, let error) = event {
                    return error.status == expected
                }
                return false
            }, "status should read as \(expected) from \(raw)")
        }
    }

    /// The spec requires pending text/reasoning to be flushed BEFORE the
    /// terminal event, otherwise the last streamed texts of a failed turn are
    /// lost when the adapter cleans up the session.
    func testExecutionFailedFlushesPendingTextBeforeTerminalEvent() {
        let sessionId = "ses_flush_\(UUID().uuidString)"
        let messageId = "msg_\(UUID().uuidString)"
        let part = OpencodeHookEnvelope(
            origin: "opencode",
            type: "message.part.updated",
            properties: [
                "sessionID": AnyCodable(sessionId),
                "cwd": AnyCodable("/tmp/flush-project"),
                "part": AnyCodable([
                    "type": "text",
                    "messageID": messageId,
                    "text": "partial answer before failure",
                ] as [String: Any]),
            ]
        )
        _ = OpencodeHookAdapter.adapt(part)

        let failed = OpencodeHookEnvelope(
            origin: "opencode",
            type: "opencode.execution.failed",
            properties: [
                "sessionID": AnyCodable(sessionId),
                "cwd": AnyCodable("/tmp/flush-project"),
                "error": AnyCodable([
                    "type": "http",
                    "message": "boom",
                ] as [String: Any]),
            ]
        )
        let events = OpencodeHookAdapter.adapt(failed)
        guard let textIndex = events.firstIndex(where: { event in
            if case .assistantText(_, _, let text, let mid) = event {
                return text == "partial answer before failure" && mid == messageId
            }
            return false
        }) else {
            return XCTFail("pending text must be flushed before the terminal event, got \(events)")
        }
        guard let failedIndex = events.firstIndex(where: { event in
            if case .executionFailed = event { return true }
            return false
        }) else {
            return XCTFail("opencode.execution.failed should emit .executionFailed, got \(events)")
        }
        XCTAssertLessThan(textIndex, failedIndex, "flushed text must precede the failure event")
    }

    // MARK: - execution interrupted

    func testExecutionInterruptedProducesInterruptedEventWithReason() {
        let sessionId = "ses_intr_\(UUID().uuidString)"
        let envelope = OpencodeHookEnvelope(
            origin: "opencode",
            type: "opencode.execution.interrupted",
            properties: [
                "sessionID": AnyCodable(sessionId),
                "cwd": AnyCodable("/tmp/intr-project"),
                "reason": AnyCodable("user"),
            ]
        )
        let events = OpencodeHookAdapter.adapt(envelope)
        guard let match = events.first(where: { event in
            if case .executionInterrupted = event { return true }
            return false
        }) else {
            return XCTFail("opencode.execution.interrupted should emit .executionInterrupted, got \(events)")
        }
        if case .executionInterrupted(let sid, _, let reason) = match {
            XCTAssertEqual(sid, sessionId)
            XCTAssertEqual(reason, "user")
        }
    }

    // MARK: - session removed

    func testSessionRemovedProducesRemovedEventWithReason() {
        let sessionId = "ses_removed_\(UUID().uuidString)"
        let envelope = OpencodeHookEnvelope(
            origin: "opencode",
            type: "opencode.sessionRemoved",
            properties: [
                "sessionID": AnyCodable(sessionId),
                "cwd": AnyCodable("/tmp/removed-project"),
                "reason": AnyCodable("deleted"),
            ]
        )
        let events = OpencodeHookAdapter.adapt(envelope)
        guard let match = events.first(where: { event in
            if case .sessionRemoved = event { return true }
            return false
        }) else {
            return XCTFail("opencode.sessionRemoved should emit .sessionRemoved, got \(events)")
        }
        if case .sessionRemoved(let sid, _, let reason) = match {
            XCTAssertEqual(sid, sessionId)
            XCTAssertEqual(reason, "deleted")
        }
    }

    // MARK: - Unknown compat events are ignored

    func testUnknownCompatEventIsIgnored() {
        let envelope = OpencodeHookEnvelope(
            origin: "opencode",
            type: "opencode.not.a.real.event",
            properties: ["sessionID": AnyCodable("ses_unknown_\(UUID().uuidString)")]
        )
        let events = OpencodeHookAdapter.adapt(envelope)
        XCTAssertTrue(events.isEmpty, "unknown compat events must be dropped, got \(events)")
    }
}
