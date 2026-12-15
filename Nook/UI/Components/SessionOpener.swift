//
//  SessionOpener.swift
//  Nook
//
//  The single degraded action for "the user must handle this in the agent
//  Resolves a session's host into either terminal focus or desktop-app launch
//  and reports whether the action actually succeeded, so UI can show feedback
//  instead of silently doing nothing.
//

import AppKit

enum SessionOpenDestination {
    case terminal(SessionState)
    case app(ExternalAgentOpenTarget)
}

@MainActor
protocol AppLaunching {
    /// - Returns: `true` once the app took focus.
    func open(_ target: ExternalAgentOpenTarget) async -> Bool
}

@MainActor
protocol TerminalFocusing {
    /// - Returns: `true` once a terminal window took focus.
    func focus(_ session: SessionState) async -> Bool
}

@MainActor
struct LiveAppLauncher: AppLaunching {
    func open(_ target: ExternalAgentOpenTarget) async -> Bool {
        await ExternalAgentLauncher.open(target)
    }
}

@MainActor
struct LiveTerminalFocuser: TerminalFocusing {
    func focus(_ session: SessionState) async -> Bool {
        await TerminalFocusHelper.tryFocusTerminal(for: session)
    }
}

@MainActor
struct SessionOpener {
    let appLauncher: AppLaunching
    let terminalFocuser: TerminalFocusing

    init(appLauncher: AppLaunching, terminalFocuser: TerminalFocusing) {
        self.appLauncher = appLauncher
        self.terminalFocuser = terminalFocuser
    }

    static let live = SessionOpener(
        appLauncher: LiveAppLauncher(),
        terminalFocuser: LiveTerminalFocuser()
    )

    /// Where "Open" should send the user for this session, or `nil` when
    /// there is nowhere to go.
    ///
    /// Reads the precomputed `host` only — never probes the process tree.
    func destination(for session: SessionState) -> SessionOpenDestination? {
        switch session.host {
        case .terminal?:
            return .terminal(session)
        case .desktop(let bundleURL)?:
            if let bundleURL {
                return .app(ExternalAgentLauncher.desktopTarget(for: session.provider, bundleURL: bundleURL))
            }
            if let appName = session.provider.desktopAppName {
                return .app(ExternalAgentOpenTarget(appName: appName))
            }
            return nil
        case .unknown?, nil:
            if session.isInTmux || session.tty != nil {
                return .terminal(session)
            }
            if let appName = session.provider.desktopAppName {
                return .app(ExternalAgentOpenTarget(appName: appName))
            }
            if session.pid != nil {
                return .terminal(session)
            }
            return nil
        }
    }

    @discardableResult
    func open(_ destination: SessionOpenDestination) async -> Bool {
        switch destination {
        case .terminal(let session):
            return await terminalFocuser.focus(session)
        case .app(let target):
            return await appLauncher.open(target)
        }
    }
}
