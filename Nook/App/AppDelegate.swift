import AppKit
import IOKit
import Mixpanel
import SwiftUI
import os.log

class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowManager: WindowManager?
    private var screenObserver: ScreenObserver?
    private var sessionRuntime: SessionRuntime?
    private let isTestHost = AppRuntimeEnvironment.isXCTestHost()

    static var shared: AppDelegate?

    private var mixpanel: MixpanelInstance? {
        Mixpanel.safeMainInstance()
    }

    var windowController: NotchWindowController? {
        windowManager?.windowController
    }

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Tests exercise domain logic without installing hooks, taking the real
        // socket, creating windows, or sending telemetry from the host process.
        guard !isTestHost else { return }

        if !ensureSingleInstance() {
            NSApplication.shared.terminate(nil)
            return
        }

        // (scroller style override removed 2026-07-02: all three
        // attempts to set overlay globally crashed at launch:
        //   1) +[NSScroller setPreferredScrollerStyle:] — selector
        //      does not exist in AppKit
        //   2) NSScrollView.appearance().scrollerStyle — Swift
        //      resolves `appearance` to NSAppearanceCustomization
        //      instance property, not the +appearance class method
        //   3) NSClassFromString("NSScrollView") +
        //      perform("appearance") — also unrecognized (no
        //      class-level +appearance method exists in AppKit
        //      public API)
        // See docs/specs/2026-07-01-picker-panel-height-redesign.md
        // "决策 0" for the full investigation log. The picker-panel-height
        // redesign made the buffer obsolete — panel maxHeight equals
        // ScrollView contentSize at every frame (compile-time row heights),
        // so no slack is needed.)

        AppSettings.registerDefaults()

        // Register AskUserQuestion reply providers on the MainActor.
        // applicationDidFinishLaunching always runs on the main thread, so
        // assumeIsolated is safe here (QuestionReplyProviderRegistry.shared
        // is @MainActor-isolated).
        MainActor.assumeIsolated {
            let reg = QuestionReplyProviderRegistry.shared
            reg.register(OpencodeQuestionReplyProvider())
            reg.register(TerminalFallbackProvider(provider: .claude))
            reg.register(TerminalFallbackProvider(provider: .codex))
            reg.register(TerminalFallbackProvider(provider: .cursor))
            reg.register(TerminalFallbackProvider(provider: .antigravity))
        }

        // Start the on-disk debug log mirror as early as possible so
        // that startup-time diagnostics (hook installer, socket bind)
        // are captured. The file is recreated on every launch.
        if AppSettings.debugLogEnabled {
            DebugLog.shared.enable()
            DebugLog.shared.log(
                Logger(subsystem: "com.celestial.Nook", category: "App"),
                level: .default,
                "app launched, debug log enabled → \(DebugLog.fileURL.path)"
            )
        }

        Mixpanel.initialize(token: "49814c1436104ed108f3fc4735228496")

        let distinctId = getOrCreateDistinctId()
        mixpanel?.identify(distinctId: distinctId)

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        let osVersion = Foundation.ProcessInfo.processInfo.operatingSystemVersionString

        mixpanel?.registerSuperProperties([
            "app_version": version,
            "build_number": build,
            "macos_version": osVersion
        ])

        fetchAndRegisterClaudeVersion()

        mixpanel?.people.set(properties: [
            "app_version": version,
            "build_number": build,
            "macos_version": osVersion
        ])

        mixpanel?.track(event: "App Launched")
        mixpanel?.flush()

        if AppSettings.autoInstallHooks {
            if AppSettings.claudeHooksEnabled { HookInstaller.installIfNeeded() }
            if AppSettings.codexHooksEnabled { CodexHookInstaller.installIfNeeded() }
            if AppSettings.opencodeHooksEnabled { OpencodeHookInstaller.installIfNeeded() }
            if AppSettings.cursorHooksEnabled { CursorHookInstaller.installIfNeeded() }
            if AppSettings.antigravityHooksEnabled { AntigravityHookInstaller.installIfNeeded() }
            if AppSettings.traeHooksEnabled { TraeHookInstaller.installIfNeeded() }
            if AppSettings.workBuddyHooksEnabled { WorkBuddyHookInstaller.installIfNeeded() }
        }
        NSApplication.shared.setActivationPolicy(.accessory)

        sessionRuntime = SessionRuntime()
        sessionRuntime?.start()

        windowManager = WindowManager()
        _ = windowManager?.setupNotchWindow()

        screenObserver = ScreenObserver { [weak self] in
            self?.handleScreenChange()
        }

    }

    @MainActor
    private func handleScreenChange() {
        _ = windowManager?.setupNotchWindow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !isTestHost else { return }
        sessionRuntime?.stop()
        sessionRuntime = nil
        MusicAudioAnalyzer.shared.stop()
        mixpanel?.flush()
        screenObserver = nil
    }

    private func getOrCreateDistinctId() -> String {
        let key = "mixpanel_distinct_id"

        if let existingId = UserDefaults.standard.string(forKey: key) {
            return existingId
        }

        let platformExpert = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("IOPlatformExpertDevice")
        )
        defer { IOObjectRelease(platformExpert) }

        if let uuid = IORegistryEntryCreateCFProperty(
            platformExpert,
            kIOPlatformUUIDKey as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? String {
            UserDefaults.standard.set(uuid, forKey: key)
            return uuid
        }

        let newId = UUID().uuidString
        UserDefaults.standard.set(newId, forKey: key)
        return newId
    }

    private func fetchAndRegisterClaudeVersion() {
        let claudeProjectsDir = ClaudePaths.projectsDir

        guard let projectDirs = try? FileManager.default.contentsOfDirectory(
            at: claudeProjectsDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return }

        var latestFile: URL?
        var latestDate: Date?

        for projectDir in projectDirs {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: projectDir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: .skipsHiddenFiles
            ) else { continue }

            for file in files where file.pathExtension == "jsonl" && !file.lastPathComponent.hasPrefix("agent-") {
                if let attrs = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
                   let modDate = attrs.contentModificationDate {
                    if latestDate == nil || modDate > latestDate! {
                        latestDate = modDate
                        latestFile = file
                    }
                }
            }
        }

        guard let jsonlFile = latestFile,
              let handle = FileHandle(forReadingAtPath: jsonlFile.path) else { return }
        defer { try? handle.close() }

        let data = handle.readData(ofLength: 8192)
        guard let content = String(data: data, encoding: .utf8) else { return }

        for line in content.components(separatedBy: .newlines) where !line.isEmpty {
            guard let lineData = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let version = json["version"] as? String else { continue }

            mixpanel?.registerSuperProperties(["claude_code_version": version])
            mixpanel?.people.set(properties: ["claude_code_version": version])
            return
        }
    }

    private func ensureSingleInstance() -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.celestial.Nook"
        let runningApps = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == bundleID
        }

        if runningApps.count > 1 {
            if let existingApp = runningApps.first(where: { $0.processIdentifier != getpid() }) {
                existingApp.activate()
            }
            return false
        }

        return true
    }
}
