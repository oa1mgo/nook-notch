//
//  WorkBuddyHookInstaller.swift
//  Nook
//
//  Installs WorkBuddy (Tencent CodeBuddy desktop) lifecycle hooks that forward
//  agent events into Nook via the shared Unix socket.
//
//  WorkBuddy keeps its user-level configuration in
//  `~/.workbuddy/settings.json` under the top-level `hooks` key (Claude
//  compatible schema). User-defined entries are preserved; Nook only owns the
//  entries whose command contains `nook-workbuddy-hook.py`.
//

import Foundation

struct WorkBuddyHookInstaller {
    private static let bridgeScriptName = "nook-workbuddy-hook.py"
    private static let settingsFileName = "settings.json"

    /// The events Nook consumes. WorkBuddy omits `matcher` for match-all, which
    /// is also how a user-defined entry looks — so no matcher is emitted.
    private static let hookEvents: [String] = [
        "SessionStart",
        "UserPromptSubmit",
        "PreToolUse",
        "PermissionRequest",
        "PostToolUse",
        "PostToolUseFailure",
        "Stop",
        "Notification",
    ]

    /// - Returns: `true` when every directory was configured, `false` when an
    ///   existing settings.json could not be read or parsed (left untouched).
    @discardableResult
    static func installIfNeeded(directories: [URL] = AgentPathsResolver.workbuddyDirectories) -> Bool {
        var installed = true
        for directory in directories {
            installed = install(in: directory) && installed
        }
        return installed
    }

    static func uninstall(directories: [URL] = AgentPathsResolver.workbuddyDirectories) {
        for directory in directories {
            uninstall(in: directory)
        }
    }

    static func isInstalled(directories: [URL] = AgentPathsResolver.workbuddyDirectories) -> Bool {
        directories.contains { isInstalled(in: $0) }
    }

    // MARK: - Per-directory work

    private static func install(in directory: URL) -> Bool {
        let hooksDir = directory.appendingPathComponent("hooks")
        let bridgeScript = hooksDir.appendingPathComponent(bridgeScriptName)
        let settingsFile = directory.appendingPathComponent(settingsFileName)

        try? FileManager.default.createDirectory(at: hooksDir, withIntermediateDirectories: true)
        installBridgeScript(at: bridgeScript)
        return installHooksConfiguration(settingsFile: settingsFile, bridgeScript: bridgeScript)
    }

    private static func uninstall(in directory: URL) {
        let hooksDir = directory.appendingPathComponent("hooks")
        let bridgeScript = hooksDir.appendingPathComponent(bridgeScriptName)
        let settingsFile = directory.appendingPathComponent(settingsFileName)

        try? FileManager.default.removeItem(at: bridgeScript)

        guard let data = try? Data(contentsOf: settingsFile),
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

        writeSettingsJSON(json, to: settingsFile)
    }

    private static func isInstalled(in directory: URL) -> Bool {
        let bridgeScript = directory
            .appendingPathComponent("hooks")
            .appendingPathComponent(bridgeScriptName)
        let settingsFile = directory.appendingPathComponent(settingsFileName)

        guard FileManager.default.fileExists(atPath: bridgeScript.path),
              let data = try? Data(contentsOf: settingsFile),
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
                        event["origin"] = "workbuddy"
                        payload = (json.dumps(event, separators=(",", ":")) + "\\n").encode("utf-8")
                except Exception:
                    pass

                forward(payload)

            # Pass-through response: never block tool execution or override
            # WorkBuddy's own approval flow.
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

    // MARK: - settings.json

    /// - Returns: `false` when the existing file is unreadable or malformed, in
    ///   which case it is left untouched instead of being overwritten (this file
    ///   also holds unrelated WorkBuddy settings).
    private static func installHooksConfiguration(settingsFile: URL, bridgeScript: URL) -> Bool {
        guard case .success(var json) = HookConfigFile.loadOrStart(settingsFile) else {
            return false
        }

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
            "command": command,
            "timeout": 5
        ]

        for event in hookEvents {
            let existingEntries = hooks[event] as? [[String: Any]] ?? []
            hooks[event] = existingEntries + [["hooks": [handler]]]
        }

        json["hooks"] = hooks
        writeSettingsJSON(json, to: settingsFile)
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

    private static func writeSettingsJSON(_ json: [String: Any], to settingsFile: URL) {
        guard JSONSerialization.isValidJSONObject(json),
              let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        // Skip no-op writes so a running WorkBuddy keeps its loaded config
        // (same failure class as Trae: replaced config files stop being
        // picked up until the app restarts).
        if let existing = try? Data(contentsOf: settingsFile), existing == data {
            return
        }
        try? data.write(to: settingsFile, options: .atomic)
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
