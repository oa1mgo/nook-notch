//
//  MiniMaxHookInstaller.swift
//  Nook
//
//  Installs MiniMax Code lifecycle hooks that forward agent events into Nook
//  via the shared Unix socket.
//
//  MiniMax Code reads user-level hooks from `~/.minimax/hooks.json`:
//
//      {
//        "enabled": true,
//        "hooks": {
//          "<Event>": [
//            { "hooks": [ { "type": "command", "name": "...",
//                           "command": "...", "timeout": 5 } ] }
//          ]
//        }
//      }
//
//  The top-level `enabled` flag is required or no hook runs. User-defined
//  entries are preserved; Nook only owns entries whose command contains
//  `nook-minimax-hook.py`.
//

import Foundation

struct MiniMaxHookInstaller {
    private static let bridgeScriptName = "nook-minimax-hook.py"
    private static let configFileName = "hooks.json"

    /// Events Nook consumes. `matcher` is omitted so each group matches all
    /// tools (MiniMax treats a missing matcher as match-all).
    private static let hookEvents: [String] = [
        "SessionStart",
        "UserPromptSubmit",
        "PreToolUse",
        "PermissionRequest",
        "PostToolUse",
        "SubagentStart",
        "SubagentStop",
        "Stop",
        "SessionEnd",
    ]

    /// - Returns: `true` when every directory was configured, `false` when an
    ///   existing hooks.json could not be read or parsed (left untouched).
    @discardableResult
    static func installIfNeeded(directories: [URL] = AgentPathsResolver.minimaxDirectories) -> Bool {
        var installed = true
        for directory in directories {
            installed = install(in: directory) && installed
        }
        return installed
    }

    static func uninstall(directories: [URL] = AgentPathsResolver.minimaxDirectories) {
        for directory in directories {
            uninstall(in: directory)
        }
    }

    static func isInstalled(directories: [URL] = AgentPathsResolver.minimaxDirectories) -> Bool {
        directories.contains { isInstalled(in: $0) }
    }

    // MARK: - Per-directory work

    private static func install(in directory: URL) -> Bool {
        let hooksDir = directory.appendingPathComponent("hooks")
        let bridgeScript = hooksDir.appendingPathComponent(bridgeScriptName)
        let configFile = directory.appendingPathComponent(configFileName)

        try? FileManager.default.createDirectory(at: hooksDir, withIntermediateDirectories: true)
        installBridgeScript(at: bridgeScript)
        return installHooksConfiguration(configFile: configFile, bridgeScript: bridgeScript)
    }

    private static func uninstall(in directory: URL) {
        let hooksDir = directory.appendingPathComponent("hooks")
        let bridgeScript = hooksDir.appendingPathComponent(bridgeScriptName)
        let configFile = directory.appendingPathComponent(configFileName)

        try? FileManager.default.removeItem(at: bridgeScript)

        guard let data = try? Data(contentsOf: configFile),
              var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var hooks = json["hooks"] as? [String: Any] else {
            return
        }

        for (event, value) in hooks {
            guard value is [Any] else { continue }
            if let cleaned = removingNookHooks(from: value) {
                hooks[event] = cleaned
            } else {
                hooks.removeValue(forKey: event)
            }
        }

        if hooks.isEmpty {
            json.removeValue(forKey: "hooks")
        } else {
            json["hooks"] = hooks
        }

        writeHooksJSON(json, to: configFile)
    }

    private static func isInstalled(in directory: URL) -> Bool {
        let bridgeScript = directory
            .appendingPathComponent("hooks")
            .appendingPathComponent(bridgeScriptName)
        let configFile = directory.appendingPathComponent(configFileName)

        guard FileManager.default.fileExists(atPath: bridgeScript.path),
              let data = try? Data(contentsOf: configFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any] else {
            return false
        }

        return hooks.values.contains { containsNookHook($0) }
    }

    // MARK: - Bridge

    private static func installBridgeScript(at bridgeScript: URL) {
        let script = """
        #!/usr/bin/env python3
        import json
        import socket
        import sys

        SOCKET_PATH = "/tmp/nook.sock"

        def forward(payload):
            try:
                sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                sock.settimeout(2)
                sock.connect(SOCKET_PATH)
                sock.sendall(payload)
                sock.close()
            except OSError:
                pass

        def main():
            raw = sys.stdin.buffer.read()

            if raw.strip():
                payload = raw
                try:
                    event = json.loads(raw.decode("utf-8"))
                    if isinstance(event, dict):
                        event["origin"] = "minimax"
                        payload = (json.dumps(event, separators=(",", ":")) + "\\n").encode("utf-8")
                except Exception:
                    pass

                forward(payload)

            # Pass-through response: never block tool execution or override
            # MiniMax Code's own approval flow.
            sys.stdout.write("{}")
            sys.stdout.flush()

        if __name__ == "__main__":
            main()
        """

        try? script.write(to: bridgeScript, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: bridgeScript.path
        )
    }

    // MARK: - hooks.json

    /// - Returns: `false` when the existing file is unreadable or malformed, in
    ///   which case it is left untouched instead of being overwritten.
    private static func installHooksConfiguration(configFile: URL, bridgeScript: URL) -> Bool {
        guard case .success(var json) = HookConfigFile.loadOrStart(configFile) else {
            return false
        }

        // Required for any hook to run.
        json["enabled"] = true

        var hooks = json["hooks"] as? [String: Any] ?? [:]

        // Drop stale Nook entries (e.g. a moved bridge script path) before
        // appending the current ones so reinstalling stays idempotent.
        for (event, value) in hooks {
            guard value is [Any] else { continue }
            if let cleaned = removingNookHooks(from: value) {
                hooks[event] = cleaned
            } else {
                hooks.removeValue(forKey: event)
            }
        }

        let command = "\(detectPythonExecutable()) \(shellQuote(bridgeScript.path))"
        let handler: [String: Any] = [
            "type": "command",
            "name": "nook-minimax",
            "command": command,
            "timeout": 5
        ]

        for event in hookEvents {
            let existingEntries = hooks[event] as? [[String: Any]] ?? []
            hooks[event] = existingEntries + [["hooks": [handler]]]
        }

        json["hooks"] = hooks
        writeHooksJSON(json, to: configFile)
        return true
    }

    /// Returns the cleaned entry array, or nil when nothing remains.
    private static func removingNookHooks(from value: Any) -> [[String: Any]]? {
        guard let entries = value as? [[String: Any]] else { return nil }

        var cleaned: [[String: Any]] = []
        for entry in entries {
            if isNookHook(entry) {
                continue
            }
            if var nestedHooks = entry["hooks"] as? [[String: Any]] {
                nestedHooks.removeAll(where: isNookHook)
                if nestedHooks.isEmpty {
                    continue
                }
                var updatedEntry = entry
                updatedEntry["hooks"] = nestedHooks
                cleaned.append(updatedEntry)
                continue
            }
            cleaned.append(entry)
        }

        return cleaned.isEmpty ? nil : cleaned
    }

    private static func containsNookHook(_ value: Any) -> Bool {
        guard let entries = value as? [[String: Any]] else { return false }
        for entry in entries {
            if isNookHook(entry) {
                return true
            }
            if let nestedHooks = entry["hooks"] as? [[String: Any]],
               nestedHooks.contains(where: isNookHook) {
                return true
            }
        }
        return false
    }

    private static func writeHooksJSON(_ json: [String: Any], to configFile: URL) {
        guard JSONSerialization.isValidJSONObject(json),
              let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        // Skip no-op writes so a running MiniMax Code keeps its loaded config
        // (same failure class as Trae/WorkBuddy: a replaced config file stops
        // being picked up until the app restarts).
        if let existing = try? Data(contentsOf: configFile), existing == data {
            return
        }
        try? data.write(to: configFile, options: .atomic)
    }

    private nonisolated static func isNookHook(_ hook: [String: Any]) -> Bool {
        let command = hook["command"] as? String ?? ""
        return command.contains(bridgeScriptName)
    }

    private static func detectPythonExecutable() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        process.arguments = ["python3"]

        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus == 0,
               let path = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !path.isEmpty {
                return path
            }
        } catch {}

        return "python3"
    }

    private static func shellQuote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
