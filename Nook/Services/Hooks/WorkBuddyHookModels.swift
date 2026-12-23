//
//  WorkBuddyHookModels.swift
//  Nook
//
//  WorkBuddy (Tencent CodeBuddy desktop) lifecycle hook payloads and the
//  narrow session event surface consumed by SessionStore.
//

import Foundation

/// Raw WorkBuddy hook payload received over the shared Unix socket.
///
/// WorkBuddy is Claude-compatible: its payload uses the same field names
/// (`session_id`, `cwd`, `hook_event_name`, `tool_name`, `tool_input`, ...).
/// Because the shape is identical to Claude's, the Nook bridge stamps
/// `origin: "workbuddy"` before forwarding — that explicit origin is the only
/// signal that lets the server distinguish WorkBuddy from Claude/Cursor.
struct WorkBuddyHookEnvelope: Decodable, Sendable {
    let origin: String?
    let hookEventName: String
    let sessionIdField: String?
    let cwdField: String?
    let workspaceRoots: [String]?

    let toolName: String?
    let toolUseId: String?
    let toolInput: [String: AnyCodable]?
    let toolResponse: AnyCodable?
    let toolOutput: String?

    let prompt: String?
    let lastAssistantMessage: String?
    let notificationType: String?
    let message: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case origin
        case hookEventName = "hook_event_name"
        case event
        case sessionIdField = "session_id"
        case cwdField = "cwd"
        case workspaceRoots = "workspace_roots"
        case toolName = "tool_name"
        case toolUseId = "tool_use_id"
        case toolInput = "tool_input"
        case toolResponse = "tool_response"
        case toolOutput = "tool_output"
        case prompt
        case lastAssistantMessage = "last_assistant_message"
        case notificationType = "notification_type"
        case message
        case error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        origin = try container.decodeIfPresent(String.self, forKey: .origin)
        hookEventName = try Self.decodeHookEventName(container)
        sessionIdField = try container.decodeIfPresent(String.self, forKey: .sessionIdField)
        cwdField = try container.decodeIfPresent(String.self, forKey: .cwdField)
        workspaceRoots = try container.decodeIfPresent([String].self, forKey: .workspaceRoots)
        toolName = try container.decodeIfPresent(String.self, forKey: .toolName)
        toolUseId = try container.decodeIfPresent(String.self, forKey: .toolUseId)
        toolInput = try container.decodeIfPresent([String: AnyCodable].self, forKey: .toolInput)
        toolResponse = try container.decodeIfPresent(AnyCodable.self, forKey: .toolResponse)
        toolOutput = try container.decodeIfPresent(String.self, forKey: .toolOutput)
        prompt = try container.decodeIfPresent(String.self, forKey: .prompt)
        lastAssistantMessage = try container.decodeIfPresent(String.self, forKey: .lastAssistantMessage)
        notificationType = try container.decodeIfPresent(String.self, forKey: .notificationType)
        message = try container.decodeIfPresent(String.self, forKey: .message)
        error = try container.decodeIfPresent(String.self, forKey: .error)
    }

    /// Only the Nook bridge stamps `origin`. Claude payloads share the same
    /// `hook_event_name` shape, so an explicit origin is required to avoid
    /// classifying a Claude event as WorkBuddy.
    var isWorkBuddyPayload: Bool {
        origin?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "workbuddy"
    }

    var sessionId: String {
        sessionIdField?.nilIfBlank ?? "workbuddy-session"
    }

    /// Empty when the payload carries no cwd (WorkBuddy's SessionStart with
    /// `source=resume` omits it). Do NOT fall back to
    /// `FileManager.default.currentDirectoryPath`: the app is launched with
    /// cwd "/", which would be stored as a bogus project name.
    var cwd: String {
        cwdField?.nilIfBlank
            ?? workspaceRoots?.lazy.compactMap({ $0.nilIfBlank }).first
            ?? ""
    }

    var normalizedEventName: String {
        hookEventName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
    }

    var displayInput: [String: String] {
        guard let toolInput else { return [:] }
        var result: [String: String] = [:]
        for (key, value) in toolInput {
            if let string = Self.stringValue(value.value), !string.isEmpty {
                result[key] = string
            }
        }
        return result
    }

    var inputSummary: String? {
        let input = displayInput
        if let command = input["command"], !command.isEmpty {
            return command
        }

        let priorityKeys = [
            "file_path", "filePath", "path", "query", "pattern",
            "url", "description", "prompt", "content"
        ]
        for key in priorityKeys {
            if let value = input[key], !value.isEmpty {
                return String(value.prefix(120))
            }
        }

        return toolName
    }

    /// WorkBuddy may omit `tool_use_id`; fall back to a stable hash of the tool
    /// name + input so a PreToolUse/PostToolUse pair resolves to the same item.
    var resolvedToolUseId: String {
        if let toolUseId = toolUseId?.nilIfBlank {
            return toolUseId
        }
        let inputSignature = (try? JSONSerialization.data(
            withJSONObject: displayInput,
            options: [.sortedKeys]
        )).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return "workbuddy-\(sessionId)-\(toolName ?? "tool")-\(Self.stableHash(inputSignature))"
    }

    var isError: Bool {
        if let error = error?.nilIfBlank {
            _ = error
            return true
        }
        guard let dict = toolResponse?.value as? [String: Any] else { return false }
        if let isError = dict["is_error"] as? Bool {
            return isError
        }
        return (dict["error"] as? String)?.nilIfBlank != nil
    }

    var toolOutputSummary: String? {
        if let output = toolOutput?.nilIfBlank {
            return output
        }
        guard let value = toolResponse?.value else { return nil }

        if let dict = value as? [String: Any] {
            let priorityKeys = [
                "output", "result", "text", "content", "stdout", "stderr",
                "message", "error"
            ]
            for key in priorityKeys {
                if let summary = Self.stringValue(dict[key])?.nilIfBlank {
                    return summary
                }
            }
            return Self.stringValue(value)?.nilIfBlank
        }

        return Self.stringValue(value)?.nilIfBlank
    }

    var errorSummary: String? {
        if let error = error?.nilIfBlank {
            return error
        }
        guard let dict = toolResponse?.value as? [String: Any] else { return nil }
        return Self.stringValue(dict["error"])?.nilIfBlank
    }

    private static func decodeHookEventName(
        _ container: KeyedDecodingContainer<CodingKeys>
    ) throws -> String {
        if let value = try container.decodeIfPresent(String.self, forKey: .hookEventName)?.nilIfBlank {
            return value
        }
        if let value = try container.decodeIfPresent(String.self, forKey: .event)?.nilIfBlank {
            return value
        }
        throw DecodingError.keyNotFound(
            CodingKeys.hookEventName,
            DecodingError.Context(
                codingPath: container.codingPath,
                debugDescription: "WorkBuddy hook payload is missing hook_event_name/event"
            )
        )
    }

    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let string as String:
            return string
        case let int as Int:
            return String(int)
        case let double as Double:
            return String(double)
        case let bool as Bool:
            return bool ? "true" : "false"
        case let dict as [String: Any]:
            guard JSONSerialization.isValidJSONObject(dict),
                  let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]) else {
                return nil
            }
            return String(data: data, encoding: .utf8)
        case let array as [Any]:
            guard JSONSerialization.isValidJSONObject(array),
                  let data = try? JSONSerialization.data(withJSONObject: array, options: []) else {
                return nil
            }
            return String(data: data, encoding: .utf8)
        default:
            return nil
        }
    }

    private static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 1469598103934665603
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(hash, radix: 16)
    }
}

/// Narrow WorkBuddy event surface consumed by SessionStore.
enum WorkBuddySessionEvent: Sendable {
    case sessionStart(sessionId: String, cwd: String)
    case processingStarted(sessionId: String, cwd: String)
    case waitingForInput(sessionId: String, cwd: String, meta: PromptMeta)
    case stop(sessionId: String, cwd: String, status: String?)
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
