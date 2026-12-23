//
//  DesktopHostDetector.swift
//  Nook
//
//  Resolves whether a session's agent process lives inside its own desktop
//  app or in a terminal, by walking the process ancestry.
//
//  This runs off the main thread. `SessionStore` precomputes the result into
//  `SessionState.host`; UI code only reads that field and never shells out.
//

import Foundation

struct DesktopHostDetector: Sendable {
    /// Injectable process-tree source so tests can supply fake ancestry
    /// without spawning real processes.
    var buildTree: @Sendable () -> [Int: ProcessInfo]

    nonisolated static let live = DesktopHostDetector {
        ProcessTreeBuilder.shared.buildTree()
    }

    /// Bundle-name needles per provider. Empty means "never detect a desktop
    /// host" (Claude Code is terminal-only).
    nonisolated static func needles(for provider: SessionProvider) -> [String] {
        switch provider {
        case .trae: return ["trae"]
        case .workbuddy: return ["workbuddy", "work buddy"]
        case .minimax: return ["minimax"]
        case .codex: return ["chatgpt", "codex"]
        case .opencode: return ["opencode"]
        case .cursor: return ["cursor"]
        case .antigravity: return ["antigravity"]
        case .claude: return []
        }
    }

    /// Walk from `pid` up to launchd looking for a matching `.app` bundle in
    /// the ancestor command paths.
    nonisolated func host(for pid: Int, provider: SessionProvider) -> SessionHost {
        let needles = Self.needles(for: provider)
        guard !needles.isEmpty else { return .unknown }

        let tree = buildTree()
        var current = pid
        var depth = 0

        while current > 1, depth < 24 {
            guard let info = tree[current] else {
                // Nothing known about the starting pid means the ancestry probe
                // itself failed (`ps` unavailable, transient error). That is not
                // evidence of a terminal — say so and let the caller fall back.
                return depth == 0 ? .unknown : .terminal
            }

            if let bundleURL = Self.appBundleURL(inCommand: info.command) {
                let name = bundleURL.deletingPathExtension().lastPathComponent.lowercased()
                if needles.contains(where: { name.contains($0) }) {
                    return .desktop(bundleURL: bundleURL)
                }
            }

            current = info.ppid
            depth += 1
        }

        return .terminal
    }

    /// Extracts the enclosing `.app` bundle path from an executable path such
    /// as `/Applications/Trae.app/Contents/MacOS/Trae`.
    nonisolated static func appBundleURL(inCommand command: String) -> URL? {
        guard command.hasPrefix("/"), let range = command.range(of: ".app/") else {
            return nil
        }
        return URL(fileURLWithPath: String(command[..<range.lowerBound]) + ".app")
    }
}
