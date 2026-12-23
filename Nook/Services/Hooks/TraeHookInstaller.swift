//
//  TraeHookInstaller.swift
//  Nook
//
//  Installs Trae lifecycle hooks that forward agent events into Nook via the
//  shared Unix socket.
//
//  Trae ships two config roots: `~/.trae-cn` (CN build) and `~/.trae`
//  (international build). Whichever exists receives its own bridge script and
//  `hooks.json` entries; user-defined hooks are preserved.
//

import Foundation

struct TraeHookInstaller {
    private static let bridgeScriptName = "nook-trae-hook.py"

    /// The six events Trae currently supports. Trae compiles `matcher` as a
    /// regex (an invalid pattern makes the group get skipped), so match-all is
    /// expressed as `.*` rather than `*`.
    private static let hookEvents: [(event: String, matcher: String?)] = [
        ("SessionStart", nil),
        ("UserPromptSubmit", nil),
        ("PreToolUse", ".*"),
        ("PostToolUse", ".*"),
        ("Stop", nil),
        ("Notification", nil),
    ]

    /// - Returns: `true` when every directory was configured, `false` when an
    ///   existing hooks.json could not be read or parsed (left untouched).
    @discardableResult
    static func installIfNeeded(directories: [URL] = AgentPathsResolver.traeDirectories) -> Bool {
        var installed = true
        for directory in directories {
            installed = install(in: directory) && installed
        }
        return installed
    }

    static func uninstall(directories: [URL] = AgentPathsResolver.traeDirectories) {
        for directory in directories {
            uninstall(in: directory)
        }
    }

    static func isInstalled(directories: [URL] = AgentPathsResolver.traeDirectories) -> Bool {
        directories.contains { isInstalled(in: $0) }
    }

    // MARK: - Per-directory work

    private static func install(in directory: URL) -> Bool {
        let hooksDir = directory.appendingPathComponent("hooks")
        let bridgeScript = hooksDir.appendingPathComponent(bridgeScriptName)
        let hooksFile = directory.appendingPathComponent("hooks.json")

        try? FileManager.default.createDirectory(at: hooksDir, withIntermediateDirectories: true)
        installBridgeScript(at: bridgeScript)
        return installHooksConfiguration(hooksFile: hooksFile, bridgeScript: bridgeScript)
    }

    private static func uninstall(in directory: URL) {
        let hooksDir = directory.appendingPathComponent("hooks")
        let bridgeScript = hooksDir.appendingPathComponent(bridgeScriptName)
        let hooksFile = directory.appendingPathComponent("hooks.json")

        try? FileManager.default.removeItem(at: bridgeScript)

        guard let data = try? Data(contentsOf: hooksFile),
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

        writeHooksJSON(json, to: hooksFile)
    }

    private static func isInstalled(in directory: URL) -> Bool {
        let bridgeScript = directory
            .appendingPathComponent("hooks")
            .appendingPathComponent(bridgeScriptName)
        let hooksFile = directory.appendingPathComponent("hooks.json")

        guard FileManager.default.fileExists(atPath: bridgeScript.path),
              let data = try? Data(contentsOf: hooksFile),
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
                        event["origin"] = "trae"
                        payload = (json.dumps(event, separators=(",", ":")) + "\\n").encode("utf-8")
                except Exception:
                    pass

                forward(payload)

            # Pass-through response: never block tool execution or override
            # Trae's own approval flow.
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
    private static func installHooksConfiguration(hooksFile: URL, bridgeScript: URL) -> Bool {
        guard case .success(var json) = HookConfigFile.loadOrStart(hooksFile) else {
            return false
        }

        json["version"] = json["version"] ?? 1

        var hooks = json["hooks"] as? [String: Any] ?? [:]

        // Drop stale Nook entries (e.g. a moved bridge script path) before
        // appending the current ones.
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

        for (event, matcher) in hookEvents {
            var group: [String: Any] = ["hooks": [handler]]
            if let matcher {
                group["matcher"] = matcher
            }

            let existingEntries = hooks[event] as? [[String: Any]] ?? []
            hooks[event] = existingEntries + [group]
        }

        json["hooks"] = hooks
        writeHooksJSON(json, to: hooksFile)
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

    private static func writeHooksJSON(_ json: [String: Any], to hooksFile: URL) {
        guard JSONSerialization.isValidJSONObject(json),
              let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        // Skip no-op writes: Trae stops executing hooks when this file is
        // replaced while it is running (observed 2026-12-07), so an
        // unchanged config must not be rewritten on every app launch.
        if let existing = try? Data(contentsOf: hooksFile), existing == data {
            return
        }
        try? data.write(to: hooksFile, options: .atomic)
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
