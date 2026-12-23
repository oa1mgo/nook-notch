//
//  MiniMaxChatItemAdapter.swift
//  Nook
//
//  Converts MiniMax hook payloads into ChatItemUpdate operations.
//
//  MiniMax exposes no transcript file to Nook, so the hook stream is the only
//  content source. Assistant output surfaces once per turn via Stop's
//  `last_assistant_message`.
//

import Foundation

final class MiniMaxChatItemAdapter: @unchecked Sendable {
    nonisolated static let shared = MiniMaxChatItemAdapter()

    struct Result: Sendable {
        var chatItemUpdates: [ChatItemUpdate]
        var passthroughEvents: [MiniMaxSessionEvent]
    }

    private init() {}

    func adaptAndConvert(_ envelope: MiniMaxHookEnvelope) -> Result {
        guard envelope.isMiniMaxPayload else {
            return Result(chatItemUpdates: [], passthroughEvents: [])
        }

        let updates = updates(from: envelope)
        var events: [MiniMaxSessionEvent] = []
        if let event = MiniMaxHookAdapter.adapt(envelope) {
            events.append(event)
        }

        return Result(chatItemUpdates: updates, passthroughEvents: events)
    }

    nonisolated func clearSession(_: String) {}

    private func updates(from envelope: MiniMaxHookEnvelope) -> [ChatItemUpdate] {
        let timestamp = Date()

        switch envelope.normalizedEventName {
        case "userpromptsubmit":
            guard let prompt = envelope.prompt?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !prompt.isEmpty else {
                return []
            }
            let id = "minimax-\(envelope.sessionId)-prompt-\(Self.stableHash(prompt))"
            return [ChatItemUpdate(
                id: id,
                sessionId: envelope.sessionId,
                block: .userPrompt(prompt),
                ordering: .timestamp(timestamp),
                mutation: .insert,
                provider: .minimax,
                messageTimestamp: timestamp
            )]

        case "pretooluse":
            guard let toolName = envelope.toolName else { return [] }
            let toolId = ChatItemIdFactory.toolId(provider: .minimax, rawId: envelope.resolvedToolUseId)
            return [ChatItemUpdate(
                id: toolId,
                sessionId: envelope.sessionId,
                block: .toolCall(ChatItemToolCall(
                    toolId: toolId,
                    name: toolName,
                    input: displayInput(envelope),
                    status: .running,
                    result: nil,
                    structuredResult: nil,
                    subagentTools: []
                )),
                ordering: .timestamp(timestamp),
                mutation: .insert,
                provider: .minimax,
                messageTimestamp: timestamp
            )]

        case "posttooluse":
            guard let toolName = envelope.toolName else { return [] }
            let toolId = ChatItemIdFactory.toolId(provider: .minimax, rawId: envelope.resolvedToolUseId)
            let isError = envelope.isError
            let toolBlock = ChatItemBlock.toolCall(ChatItemToolCall(
                toolId: toolId,
                name: toolName,
                input: displayInput(envelope),
                status: isError ? .error : .success,
                result: isError ? envelope.errorSummary : envelope.toolOutputSummary,
                structuredResult: nil,
                subagentTools: []
            ))
            // Insert first so a PostToolUse without a matching PreToolUse still
            // creates a completed item; the updateStatus then resolves the pair.
            return [
                ChatItemUpdate(
                    id: toolId,
                    sessionId: envelope.sessionId,
                    block: toolBlock,
                    ordering: .timestamp(timestamp),
                    mutation: .insert,
                    provider: .minimax,
                    isError: isError,
                    messageTimestamp: timestamp
                ),
                ChatItemUpdate(
                    id: toolId,
                    sessionId: envelope.sessionId,
                    block: toolBlock,
                    ordering: .timestamp(timestamp),
                    mutation: .updateStatus,
                    provider: .minimax,
                    isError: isError,
                    messageTimestamp: timestamp
                )
            ]

        case "stop":
            guard let text = envelope.lastAssistantMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                return []
            }
            let id = "minimax-\(envelope.sessionId)-assistant-\(Self.stableHash(text))"
            return [ChatItemUpdate(
                id: id,
                sessionId: envelope.sessionId,
                block: .assistantText(text),
                ordering: .timestamp(timestamp),
                mutation: .insert,
                provider: .minimax,
                messageTimestamp: timestamp
            )]

        default:
            return []
        }
    }

    private func displayInput(_ envelope: MiniMaxHookEnvelope) -> [String: String] {
        let input = envelope.displayInput
        if !input.isEmpty { return input }
        if let summary = envelope.inputSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            return ["summary": summary]
        }
        return [:]
    }

    private nonisolated static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 1469598103934665603
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(hash, radix: 16)
    }
}
