import Foundation

struct AgentPathsResolver {

    static func directory(for provider: SessionProvider) -> URL {
        switch provider {
        case .claude:
            return ClaudePaths.claudeDir
        case .codex:
            return homeDir.appendingPathComponent(".codex")
        case .opencode:
            return homeDir.appendingPathComponent(".config/opencode")
        case .cursor:
            return homeDir.appendingPathComponent(".cursor")
        case .antigravity:
            return homeDir.appendingPathComponent(".gemini/config")
        case .trae:
            return traeDirectories.first ?? homeDir.appendingPathComponent(".trae")
        case .workbuddy:
            return homeDir.appendingPathComponent(".workbuddy")
        case .minimax:
            return homeDir.appendingPathComponent(".minimax")
        }
    }

    /// Trae ships separate CN (`~/.trae-cn`) and international (`~/.trae`)
    /// config roots. Both are returned when present so hooks can be installed
    /// into whichever build the user runs.
    static var traeDirectories: [URL] {
        [
            homeDir.appendingPathComponent(".trae-cn"),
            homeDir.appendingPathComponent(".trae"),
        ].filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// WorkBuddy (Tencent CodeBuddy desktop) keeps its user-level config in
    /// `~/.workbuddy`. Only directories that exist receive hook installs.
    static var workbuddyDirectories: [URL] {
        [homeDir.appendingPathComponent(".workbuddy")]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// MiniMax Code keeps its user-level config (including hooks) in
    /// `~/.minimax`. Only directories that exist receive hook installs.
    static var minimaxDirectories: [URL] {
        [homeDir.appendingPathComponent(".minimax")]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func hooksDirectory(for provider: SessionProvider) -> URL {
        switch provider {
        case .claude:
            return ClaudePaths.hooksDir
        case .codex:
            return directory(for: .codex).appendingPathComponent("hooks")
        case .opencode:
            return directory(for: .opencode).appendingPathComponent("hooks")
        case .cursor:
            return directory(for: .cursor).appendingPathComponent("hooks")
        case .antigravity:
            return directory(for: .antigravity).appendingPathComponent("hooks")
        case .trae:
            return directory(for: .trae).appendingPathComponent("hooks")
        case .workbuddy:
            return directory(for: .workbuddy).appendingPathComponent("hooks")
        case .minimax:
            return directory(for: .minimax).appendingPathComponent("hooks")
        }
    }

    static func isInstalled(_ provider: SessionProvider) -> Bool {
        if provider == .trae {
            return !traeDirectories.isEmpty
        }
        return FileManager.default.fileExists(atPath: directory(for: provider).path)
    }

    static func displayPath(for provider: SessionProvider) -> String {
        let path = directory(for: provider).path
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private static var homeDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
    }
}
