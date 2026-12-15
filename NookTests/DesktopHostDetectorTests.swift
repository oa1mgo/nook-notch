import XCTest
@testable import Nook

final class DesktopHostDetectorTests: XCTestCase {
    func testExtractsAppBundleFromExecutablePath() {
        let url = DesktopHostDetector.appBundleURL(
            inCommand: "/Applications/Trae.app/Contents/MacOS/Trae"
        )
        XCTAssertEqual(url?.path, "/Applications/Trae.app")
    }

    func testIgnoresCommandsWithoutAppBundle() {
        XCTAssertNil(DesktopHostDetector.appBundleURL(inCommand: "/usr/local/bin/node"))
    }

    func testFindsMatchingDesktopAncestor() {
        let tree: [Int: Nook.ProcessInfo] = [
            100: Nook.ProcessInfo(pid: 100, ppid: 50, command: "/usr/local/bin/node", tty: nil),
            50: ProcessInfo(
                pid: 50,
                ppid: 1,
                command: "/Applications/Trae CN.app/Contents/MacOS/Trae",
                tty: nil
            ),
            1: Nook.ProcessInfo(pid: 1, ppid: 0, command: "/sbin/launchd", tty: nil),
        ]
        let detector = DesktopHostDetector { tree }

        XCTAssertEqual(
            detector.host(for: 100, provider: .trae),
            .desktop(bundleURL: URL(fileURLWithPath: "/Applications/Trae CN.app"))
        )
    }

    func testNonMatchingAncestryIsTerminal() {
        let tree: [Int: Nook.ProcessInfo] = [
            100: Nook.ProcessInfo(pid: 100, ppid: 50, command: "/usr/local/bin/node", tty: "ttys001"),
            50: ProcessInfo(
                pid: 50,
                ppid: 1,
                command: "/Applications/iTerm.app/Contents/MacOS/iTerm2",
                tty: "ttys001"
            ),
            1: Nook.ProcessInfo(pid: 1, ppid: 0, command: "/sbin/launchd", tty: nil),
        ]
        let detector = DesktopHostDetector { tree }

        XCTAssertEqual(detector.host(for: 100, provider: .opencode), .terminal)
    }

    func testProvidersWithoutNeedlesAreUnknown() {
        let tree: [Int: Nook.ProcessInfo] = [
            100: Nook.ProcessInfo(pid: 100, ppid: 1, command: "/usr/local/bin/claude", tty: nil),
        ]
        let detector = DesktopHostDetector { tree }

        XCTAssertEqual(detector.host(for: 100, provider: .claude), .unknown)
    }
}

@MainActor
final class SessionOpenerTests: XCTestCase {
    func testTerminalHostTargetsTerminalFocus() {
        let session = makeSession(host: .terminal, pid: 42, tty: "ttys001")
        let destination = SessionOpener.live.destination(for: session)

        guard case .terminal = destination else {
            return XCTFail("Expected terminal destination, got \(String(describing: destination))")
        }
    }

    func testDesktopHostTargetsExactBundle() {
        let bundleURL = URL(fileURLWithPath: "/Applications/Trae.app")
        let session = makeSession(host: .desktop(bundleURL: bundleURL), provider: .trae)

        guard case .app(let target) = SessionOpener.live.destination(for: session) else {
            return XCTFail("Expected app destination")
        }
        XCTAssertEqual(target.bundleURL, bundleURL)
        XCTAssertEqual(target.appName, "Trae")
    }

    func testUnknownHostFallsBackToProviderDesktopApp() {
        let session = makeSession(host: .unknown, provider: .workbuddy)

        guard case .app(let target) = SessionOpener.live.destination(for: session) else {
            return XCTFail("Expected app destination")
        }
        XCTAssertEqual(target.appName, "WorkBuddy")
    }

    func testUnknownHostWithoutDesktopAppFallsBackToTerminalWhenPidExists() {
        let session = makeSession(host: .unknown, provider: .claude, pid: 42)

        guard case .terminal = SessionOpener.live.destination(for: session) else {
            return XCTFail("Expected terminal destination")
        }
    }

    func testPlainWaitingSessionWithoutHostHasNoDestination() {
        let session = makeSession(host: nil, provider: .claude)

        XCTAssertNil(SessionOpener.live.destination(for: session))
    }

    func testOpenRoutesToInjectedDependenciesAndReturnsTheirResult() async {
        let session = makeSession(host: .terminal, pid: 42, tty: "ttys001")
        let launcher = FakeAppLauncher(result: false)
        let focuser = FakeTerminalFocuser(result: true)
        let opener = SessionOpener(appLauncher: launcher, terminalFocuser: focuser)

        guard let destination = opener.destination(for: session) else {
            return XCTFail("Expected a destination")
        }
        let opened = await opener.open(destination)

        XCTAssertTrue(opened)
        XCTAssertEqual(focuser.focusedSessionIds, [session.sessionId])
        XCTAssertTrue(launcher.openedTargets.isEmpty)
    }

    private func makeSession(
        host: SessionHost?,
        provider: SessionProvider = .claude,
        pid: Int? = nil,
        tty: String? = nil
    ) -> SessionState {
        SessionState(
            sessionId: "session",
            provider: provider,
            cwd: "/tmp/project",
            pid: pid,
            tty: tty,
            host: host,
            hostResolvedForPid: pid
        )
    }
}

@MainActor
private final class FakeAppLauncher: AppLaunching {
    let result: Bool
    private(set) var openedTargets: [ExternalAgentOpenTarget] = []

    init(result: Bool) {
        self.result = result
    }

    func open(_ target: ExternalAgentOpenTarget) async -> Bool {
        openedTargets.append(target)
        return result
    }
}

@MainActor
private final class FakeTerminalFocuser: TerminalFocusing {
    let result: Bool
    private(set) var focusedSessionIds: [String] = []

    init(result: Bool) {
        self.result = result
    }

    func focus(_ session: SessionState) async -> Bool {
        focusedSessionIds.append(session.sessionId)
        return result
    }
}
