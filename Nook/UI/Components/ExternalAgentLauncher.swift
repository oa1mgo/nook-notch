//
//  ExternalAgentLauncher.swift
//  Nook
//
//  Resolves and activates a desktop coding agent. Shared by ChatView's
//  "Open <App>" bar and the session list's needs-action button, so the
//  bundle-name matching (Trae CN / international / SOLO) lives in one place.
//

import AppKit

struct ExternalAgentOpenTarget {
    let appName: String
    /// Exact bundle to activate. nil = resolve by `appName`.
    let bundleURL: URL?
    /// Known bundle identifier, used when neither a bundle URL nor an app
    /// name resolves (LaunchServices fallback).
    let bundleIdentifier: String?

    init(appName: String, bundleURL: URL? = nil, bundleIdentifier: String? = nil) {
        self.appName = appName
        self.bundleURL = bundleURL
        self.bundleIdentifier = bundleIdentifier
    }
}

@MainActor
enum ExternalAgentLauncher {
    /// Target for providers whose hooks cannot answer a prompt inline.
    static func desktopTarget(for provider: SessionProvider) -> ExternalAgentOpenTarget? {
        guard let appName = provider.desktopAppName else { return nil }
        return ExternalAgentOpenTarget(appName: appName, bundleURL: nil)
    }

    /// Target for a resolved desktop host: prefer the exact bundle, keep the
    /// provider's display name as a human-readable fallback.
    static func desktopTarget(for provider: SessionProvider, bundleURL: URL) -> ExternalAgentOpenTarget {
        if let bundle = Bundle(url: bundleURL), let identifier = bundle.bundleIdentifier {
            return ExternalAgentOpenTarget(
                appName: displayName(forBundleAt: bundleURL) ?? provider.displayName,
                bundleURL: bundleURL,
                bundleIdentifier: identifier
            )
        }
        return ExternalAgentOpenTarget(
            appName: displayName(forBundleAt: bundleURL) ?? provider.displayName,
            bundleURL: bundleURL
        )
    }

    /// Activates the target.
    ///
    /// - Returns: `true` once the app has taken focus. `false` means the open
    ///   failed **or** was only attempted through a URL scheme (no completion
    ///   callback exists), so callers must not claim success.
    @discardableResult
    static func open(_ target: ExternalAgentOpenTarget) async -> Bool {
        if let bundleURL = target.bundleURL {
            return await openApplication(at: bundleURL)
        }

        if let appURL = resolveApplication(named: target.appName) {
            return await openApplication(at: appURL)
        }

        if let identifier = target.bundleIdentifier,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
            return await openApplication(at: appURL)
        }

        // Trae registers a URL scheme; use it when the bundle isn't in the
        // usual locations. There is no launch callback, so the result is
        // unknown and reported as a failed activation.
        if target.appName == "Trae", let url = URL(string: "trae://") {
            let opened = NSWorkspace.shared.open(url)
            DebugLog.shared.write("[open] trae:// attempted, opened=\(opened)")
            return false
        }

        DebugLog.shared.write("[open] failed to resolve app: \(target.appName)")
        return false
    }

    /// Best-effort human-readable app name for a bundle path.
    static func displayName(forBundleAt bundleURL: URL) -> String? {
        if let bundle = Bundle(url: bundleURL) {
            if let name = bundle.infoDictionary?["CFBundleDisplayName"] as? String, !name.isEmpty {
                return name
            }
            if let name = bundle.infoDictionary?["CFBundleName"] as? String, !name.isEmpty {
                return name
            }
        }
        let name = bundleURL.deletingPathExtension().lastPathComponent
        return name.isEmpty ? nil : name
    }

    private static func resolveApplication(named appName: String) -> URL? {
        let fileManager = FileManager.default
        let roots = ["/Applications", NSHomeDirectory() + "/Applications"]
        let needle = appName.lowercased()

        var candidates: [URL] = []
        for root in roots {
            guard let entries = try? fileManager.contentsOfDirectory(atPath: root) else { continue }
            for entry in entries where entry.lowercased().hasSuffix(".app") && entry.lowercased().contains(needle) {
                candidates.append(URL(fileURLWithPath: root).appendingPathComponent(entry))
            }
        }

        func score(_ url: URL) -> Int {
            let name = url.deletingPathExtension().lastPathComponent.lowercased()
            if name == needle || name == "\(needle) cn" { return 0 }
            if name.contains("solo") { return 2 }
            return 1
        }

        candidates.sort { lhs, rhs in
            let lhsScore = score(lhs)
            let rhsScore = score(rhs)
            if lhsScore != rhsScore { return lhsScore < rhsScore }
            return lhs.lastPathComponent < rhs.lastPathComponent
        }

        return candidates.first
    }

    private static func openApplication(at appURL: URL) async -> Bool {
        do {
            _ = try await NSWorkspace.shared.openApplication(
                at: appURL,
                configuration: NSWorkspace.OpenConfiguration()
            )
            return true
        } catch {
            DebugLog.shared.write("[open] failed to open \(appURL.path): \(error.localizedDescription)")
            return false
        }
    }
}
