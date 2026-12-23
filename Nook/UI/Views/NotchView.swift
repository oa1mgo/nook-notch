//
//  NotchView.swift
//  Nook
//
//  The main dynamic island SwiftUI view with accurate notch shape
//

import AppKit
import Combine
import CoreGraphics
import SwiftUI

// Corner radius constants
private let cornerRadiusInsets = (
    opened: (top: CGFloat(12), bottom: CGFloat(24)),
    closed: (top: CGFloat(6), bottom: CGFloat(12))
)

struct NotchView: View {
    private struct ExpandedNotchTheme {
        let backgroundGradient: LinearGradient
        let overlayColor: Color
        let primaryText: Color
        let secondaryText: Color
        let separator: Color
        let headerIcon: Color
    }

    @ObservedObject var viewModel: NotchViewModel
    @StateObject private var sessionMonitor = SessionMonitor()
    @StateObject private var activityCoordinator = NotchActivityCoordinator.shared
    @StateObject private var musicManager = MusicManager()
    @StateObject private var musicAudioAnalyzer = MusicAudioAnalyzer.shared
    @StateObject private var performanceMonitor = PerformanceMonitor()
    @ObservedObject private var updateManager = UpdateManager.shared
    @State private var previousPendingIds: Set<String> = []
    // Session (`stableId`) pinned by the persistent live agent peek. Rotation
    // via ⌃⌘K advances from here; nil means the peek is not live.
    @State private var livePeekCursor: String?
    // Sessions already shown during the current peek sequence. Rotation keys
    // off this set instead of the cursor's index, so sessions that change
    // `lastActivity` mid-sequence cannot reorder the cursor into the tail and
    // close the peek before every session had a turn.
    @State private var livePeekVisited: Set<String> = []
    // Drives the 2s reading window for the live peek. Restarting the task on
    // every show guarantees each session gets the full 2s, unlike a global
    // periodic timer whose next tick may land immediately after a manual ⌃⌘K.
    @State private var peekRotationTask: Task<Void, Never>?
    // Pending auto-expand for a permission prompt. Automated runners can
    // reply within a few milliseconds, so we wait briefly and re-validate
    // instead of flashing the notch open for an already-resolved request.
    @State private var permissionAutoExpandTask: Task<Void, Never>?
    // Latest moment a pending request is allowed to trigger an auto-expand.
    // Reused across requests so every request gets its own grace window.
    @State private var permissionAutoExpandDeadline: Date?
    @State private var previousWaitingForInputIds: Set<String> = []
    /// Stable ids that were already answerable-question sessions on the last
    /// pass. A 1.x question can be announced in two events (waiting state
    /// first, `requestId` + options later), so "newly waiting" alone misses it.
    @State private var previousAnswerableQuestionIds: Set<String> = []
    @State private var previousCompletionNotificationMarkers: [String: Date] = [:]
    @State private var waitingForInputTimestamps: [String: Date] = [:]  // sessionId -> when it entered waitingForInput
    @State private var isVisible: Bool = false
    @State private var isHovering: Bool = false
    @State private var isBouncing: Bool = false
    // Provider currently at the FRONT of the multi-agent icon stack.
    // Other working agents are stacked behind in priority order. A
    // 2s timer rotates this cursor so each agent gets a turn at the
    // front (with the spinner color tracking along).
    @State private var carouselFront: SessionProvider?
    // IMPORTANT: Timer.publish must be a stable instance — recreating
    // it on every body evaluation (which fires often via @ObservedObject
    // updates) resets the 2-second countdown, so the timer NEVER fires.
    // deepseek-v4-flash review caught this: body re-runs ~every state
    // change, each one starts a fresh publisher → no rotation.
    private let carouselTimer = Timer.publish(every: 2.0, on: .main, in: .common).autoconnect()
    /// Drives the live agent peek carousel. Same 2s cadence as the header
    /// icon carousel: every active agent gets one turn, then the peek closes.
    private let peekRotationTimer = Timer.publish(every: 2.0, on: .main, in: .common).autoconnect()
    @AppStorage(AppSettings.notchAppearanceStyleKey) private var notchAppearanceStyleRaw = NotchAppearanceStyle.adaptiveArtwork.rawValue
    @AppStorage(AppSettings.musicEdgeGlowEnabledKey) private var musicEdgeGlowEnabled = false
    @AppStorage(AppSettings.musicAudioReactiveGlowEnabledKey) private var musicAudioReactiveGlowEnabled = false
    @AppStorage(AppSettings.vibeGlowEnabledKey) private var vibeGlowEnabled = false
    @AppStorage(AppSettings.performanceMonitorEnabledKey) private var performanceMonitorEnabled = true

    @Namespace private var activityNamespace

    /// Whether any tracked session is currently processing or compacting
    private var isAnyProcessing: Bool {
        sessionMonitor.instances.contains { $0.phase == .processing || $0.phase == .compacting }
    }

    /// Whether the peek currently on screen is the persistent live agent peek.
    private var isLiveAgentPeek: Bool {
        let peek = activityCoordinator.peekNotification
        return peek.show && peek.type == .agentStatus && livePeekCursor != nil
    }

    private var activeProcessingActivityType: NotchActivityType? {
        activeProcessingProviders.first.map { provider in
            switch provider {
            case .claude: return .claude
            case .codex: return .codex
            case .opencode: return .opencode
            case .cursor: return .cursor
            case .antigravity: return .antigravity
            case .trae: return .trae
            case .workbuddy: return .workbuddy
            case .minimax: return .minimax
            }
        }
    }

    /// All currently processing providers, in priority order
    /// (claude > codex > opencode > cursor > antigravity > trae > workbuddy). Empty if no agent is
    /// processing. Used by the closed-state header to render a
    /// stacked "peek" of icons — see `headerRow` below.
    private var activeProcessingProviders: [SessionProvider] {
        var providers: [SessionProvider] = []
        if sessionMonitor.instances.contains(where: { $0.provider == .claude && ($0.phase == .processing || $0.phase == .compacting) }) {
            providers.append(.claude)
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .codex && ($0.phase == .processing || $0.phase == .compacting) }) {
            providers.append(.codex)
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .opencode && ($0.phase == .processing || $0.phase == .compacting) }) {
            providers.append(.opencode)
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .cursor && ($0.phase == .processing || $0.phase == .compacting) }) {
            providers.append(.cursor)
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .antigravity && ($0.phase == .processing || $0.phase == .compacting) }) {
            providers.append(.antigravity)
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .trae && ($0.phase == .processing || $0.phase == .compacting) }) {
            providers.append(.trae)
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .workbuddy && ($0.phase == .processing || $0.phase == .compacting) }) {
            providers.append(.workbuddy)
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .minimax && ($0.phase == .processing || $0.phase == .compacting) }) {
            providers.append(.minimax)
        }
        return providers
    }

    /// Display order for the icon stack. Always at most 2 elements:
    /// the current `carouselFront` and the front's "next" provider in
    /// the priority-ordered active list. When the providers list
    /// changes, the current front (if still active) is preserved so
    /// the carousel doesn't jump. With 0 active providers the stack
    /// is empty; with 1 active the stack is just that one icon (no
    /// peek). With 2+ active the second icon is the front's successor
    /// in the rotation, so it changes as the front cycles.
    private var displayOrder: [SessionProvider] {
        let active = activeProcessingProviders
        guard !active.isEmpty else { return [] }
        if let front = carouselFront, let frontIndex = active.firstIndex(of: front) {
            // N=1: no peek — avoid rendering a faded ghost of the same icon.
            guard active.count > 1 else { return [front] }
            let nextIndex = (frontIndex + 1) % active.count
            return [front, active[nextIndex]]
        }
        return Array(active.prefix(2))
    }
    private var activePendingPermissionActivityType: NotchActivityType? {
        if sessionMonitor.instances.contains(where: { $0.provider == .claude && ($0.phase.isWaitingForApproval || $0.phase.isWaitingForTerminalApproval) }) {
            return .claude
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .codex && ($0.phase.isWaitingForApproval || $0.phase.isWaitingForTerminalApproval) }) {
            return .codex
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .opencode && ($0.phase.isWaitingForApproval || $0.phase.isWaitingForTerminalApproval) }) {
            return .opencode
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .cursor && ($0.phase.isWaitingForApproval || $0.phase.isWaitingForTerminalApproval) }) {
            return .cursor
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .antigravity && ($0.phase.isWaitingForApproval || $0.phase.isWaitingForTerminalApproval) }) {
            return .antigravity
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .trae && ($0.phase.isWaitingForApproval || $0.phase.isWaitingForTerminalApproval) }) {
            return .trae
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .workbuddy && ($0.phase.isWaitingForApproval || $0.phase.isWaitingForTerminalApproval) }) {
            return .workbuddy
        }
        if sessionMonitor.instances.contains(where: { $0.provider == .minimax && ($0.phase.isWaitingForApproval || $0.phase.isWaitingForTerminalApproval) }) {
            return .minimax
        }
        return nil
    }

    /// Whether any tracked session has a pending permission request
    private var hasPendingPermission: Bool {
        sessionMonitor.instances.contains { $0.phase.isWaitingForApproval || $0.phase.isWaitingForTerminalApproval }
    }

    /// Whether any tracked session is waiting for user input (done/ready state) within the display window
    private var hasWaitingForInput: Bool {
        let now = Date()
        let displayDuration: TimeInterval = 30  // Show checkmark for 30 seconds

        return waitingForInputTimestamps.values.contains { enteredAt in
            now.timeIntervalSince(enteredAt) < displayDuration
        }
    }

    // MARK: - Sizing

    private var closedNotchSize: CGSize {
        CGSize(
            width: viewModel.deviceNotchRect.width,
            height: viewModel.deviceNotchRect.height
        )
    }

    /// Extra width for expanding activities (like Dynamic Island)
    private var expansionWidth: CGFloat {
        let baseExpansion = 2 * max(0, closedNotchSize.height - 12) + 20

        if showMusicActivity {
            return baseExpansion
        }

        guard !suppressesHeaderAgentActivity else {
            return 0
        }

        let permissionIndicatorWidth: CGFloat = hasPendingPermission ? 18 : 0

        if activityCoordinator.expandingActivity.show {
            switch activityCoordinator.expandingActivity.type {
            case .claude, .codex, .opencode, .cursor, .antigravity, .trae, .workbuddy, .minimax:
                return baseExpansion + permissionIndicatorWidth
            case .none:
                break
            }
        }

        if hasPendingPermission {
            return baseExpansion + permissionIndicatorWidth
        }

        if hasWaitingForInput {
            return baseExpansion
        }

        return 0
    }

    private var notchSize: CGSize {
        switch viewModel.status {
        case .closed, .popping:
            return closedNotchSize
        case .opened:
            return viewModel.openedSize
        }
    }

    /// Width of the closed content (notch + any expansion)
    private var closedContentWidth: CGFloat {
        closedNotchSize.width + expansionWidth
    }

    // MARK: - Corner Radii

    private var topCornerRadius: CGFloat {
        viewModel.animatedTopCornerRadius
    }

    private var bottomCornerRadius: CGFloat {
        viewModel.animatedBottomCornerRadius
    }

    // Animation springs
    private let openAnimation = Animation.spring(response: 0.42, dampingFraction: 0.8, blendDuration: 0)
    private let closeAnimation = Animation.spring(response: 0.45, dampingFraction: 1.0, blendDuration: 0)

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .top) {
            // Outer container does NOT receive hits - only the notch content does
            VStack(spacing: 0) {
                panel
            }
        }
        .opacity(isVisible ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
        .onAppear {
            viewModel.closedNotchExpansionWidth = expansionWidth
            performanceMonitor.setActive(performanceMonitorEnabled)
            syncInstancesPageLayoutState()
            handleProcessingChange()
            syncVisibilityForVibeGlow()
            syncMusicAudioAnalysis()
            // On non-notched devices, keep visible so users have a target to interact with
            if !viewModel.hasPhysicalNotch {
                isVisible = true
            }
        }
        .onChange(of: viewModel.status) { oldStatus, newStatus in
            handleStatusChange(from: oldStatus, to: newStatus)
        }
        .onChange(of: sessionMonitor.pendingInstances) { _, sessions in
            handlePendingSessionsChange(sessions)
        }
        .onChange(of: sessionMonitor.instances) { _, instances in
            syncInstancesPageLayoutState()
            handleProcessingChange()
            handleWaitingForInputChange(instances)
            refreshLiveAgentPeek(instances)
        }
        .onReceive(peekRotationTimer) { _ in
            advanceLiveAgentPeek()
        }
        .onChange(of: sessionMonitor.completionNotification) { _, notification in
            guard let notification else { return }
            handleCompletionNotification(notification)
        }
        .onChange(of: musicManager.playbackState) { oldState, newState in
            syncInstancesPageLayoutState()
            handleProcessingChange()
            syncMusicAudioAnalysis()
            handleTrackChange(from: oldState, to: newState)
        }
        .onChange(of: musicEdgeGlowEnabled) { _, _ in
            syncMusicAudioAnalysis()
        }
        .onChange(of: musicAudioReactiveGlowEnabled) { _, _ in
            syncMusicAudioAnalysis()
        }
        .onChange(of: performanceMonitorEnabled) { _, isEnabled in
            performanceMonitor.setActive(isEnabled)
            syncInstancesPageLayoutState()
        }
        .onChange(of: vibeGlowEnabled) { _, _ in
            syncVisibilityForVibeGlow()
        }
        .onChange(of: expansionWidth) { _, newValue in
            viewModel.closedNotchExpansionWidth = newValue
        }
        .onChange(of: activityCoordinator.peekNotification) { _, _ in
            handlePeekNotificationChange()
        }
        // Subscription lifecycle follows the view: an addObserver in
        // onAppear leaks a token per window rebuild, so one shortcut press
        // would toggle the peek multiple times.
        .onReceive(
            NotificationCenter.default.publisher(for: .togglePeekNotification)
                .receive(on: DispatchQueue.main)
        ) { _ in
            handleTogglePeek()
        }
        // ⌃R has exactly one owner (spec §5.4): every opened page (menu /
        // settings / chat / instances) routes through here, so instances-page
        // state can never drift from the rest.
        .onReceive(viewModel.$keyboardReplyTrigger) { trigger in
            guard trigger != nil else { return }
            viewModel.keyboardReplyTrigger = nil
            handleReplyShortcut()
        }
    }

    // MARK: - Notch Layout

    private var isProcessing: Bool {
        guard activityCoordinator.expandingActivity.show else { return false }

        switch activityCoordinator.expandingActivity.type {
        case .claude, .codex, .opencode, .cursor, .antigravity, .trae, .workbuddy, .minimax:
            return true
        case .none:
            return false
        }
    }

    private var activeWaitingForInputActivityType: NotchActivityType? {
        let activeIds = Set(waitingForInputTimestamps.keys)
        guard let session = sessionMonitor.instances.first(where: { activeIds.contains($0.stableId) }) else {
            return nil
        }
        return activityType(for: session.provider)
    }

    private var closedActivityType: NotchActivityType {
        if isProcessing || hasPendingPermission {
            return activityCoordinator.expandingActivity.type
        }
        if hasWaitingForInput {
            return activeWaitingForInputActivityType ?? activityCoordinator.expandingActivity.type
        }
        return activityCoordinator.expandingActivity.type
    }

    private var closedActivityProvider: SessionProvider {
        switch closedActivityType {
        case .codex:
            return .codex
        case .opencode:
            return .opencode
        case .cursor:
            return .cursor
        case .antigravity:
            return .antigravity
        case .trae:
            return .trae
        case .workbuddy:
            return .workbuddy
        case .minimax:
            return .minimax
        case .claude, .none:
            return .claude
        }
    }

    private var closedActivityTint: Color {
        SessionLoadingStyle.tint(for: closedActivityProvider)
    }

    private func activityType(for provider: SessionProvider) -> NotchActivityType {
        switch provider {
        case .claude:
            return .claude
        case .codex:
            return .codex
        case .opencode:
            return .opencode
        case .cursor:
            return .cursor
        case .antigravity:
            return .antigravity
        case .trae:
            return .trae
        case .workbuddy:
            return .workbuddy
        case .minimax:
            return .minimax
        }
    }

    private var showMusicActivity: Bool {
        musicManager.isVisible && (usesClosedVibeMode || (!hasPendingPermission && !isAnyProcessing))
    }

    private var showCompactMusicActivity: Bool {
        viewModel.status != .opened && showMusicActivity
    }

    private var showCompactQuestionChip: Bool {
        viewModel.status != .opened && latestAnswerableQuestionSession() != nil
    }

    private var isCurrentlyViewingWaitingChat: Bool {
        guard viewModel.status == .opened, case .chat(let s) = viewModel.contentType else { return false }
        return s.phase == .waitingForInput || s.phase.isWaitingForTerminalApproval
    }

    /// Idempotency guard for question auto-expand: if the notch is already open
    /// and showing the question panel for THIS session, a repeat change event
    /// must not push a duplicate `.question` onto the nav stack.
    private func isAlreadyShowingQuestion(for session: SessionState) -> Bool {
        guard viewModel.status == .opened, case .question(let current) = viewModel.contentType else {
            return false
        }
        return current.sessionId == session.sessionId
    }

    /// Question-entry gate (spec §5.4): a session may open the question panel
    /// only when it carries a `.question` prompt AND the live answer channel
    /// is still connected (`pendingQuestionContext?.requestId != nil` for
    /// OpenCode). Shared by the compact chip, auto-expand, and ⌃R so the four
    /// entry points cannot drift. Plain waiting never qualifies.
    private func canEnterQuestion(_ session: SessionState) -> Bool {
        sessionMonitor.isAnswerableQuestion(session)
    }

    private func enterQuestionPanel(for session: SessionState) {
        viewModel.notchOpen(reason: .notification)
        viewModel.pushTo(.question(session))
    }

    private func latestAnswerableQuestionSession() -> SessionState? {
        sessionMonitor.instances
            .filter { canEnterQuestion($0) }
            .max(by: { $0.lastActivity < $1.lastActivity })
    }

    /// ⌃R router (spec §5.4): reply inline when a live question channel
    /// exists, otherwise open the agent host. Permission-only and plain
    /// waiting prompts have no ⌃R action.
    private func handleReplyShortcut() {
        let rows = SessionListOrdering.sorted(sessionMonitor.instances)
        // `keyboardSelectedIndex` indexes session rows only on the instances
        // page; menu/settings pages reuse it for their own focused items.
        let index = viewModel.keyboardSelectedIndex
        let highlighted: SessionState? = {
            guard viewModel.contentType == .instances, index >= 0, index < rows.count else { return nil }
            return rows[index]
        }()

        let questionTargets = rows.filter { canEnterQuestion($0) }
        if let target = KeyboardTargetResolver.resolve(from: questionTargets, highlighted: highlighted) {
            if !isAlreadyShowingQuestion(for: target) {
                enterQuestionPanel(for: target)
            }
            return
        }

        let openTargets = rows.filter { sessionMonitor.resolvedAction(for: $0) == .open }
        if let target = KeyboardTargetResolver.resolve(from: openTargets, highlighted: highlighted),
           let destination = SessionOpener.live.destination(for: target) {
            openFromShortcut(target, destination: destination)
            return
        }

        // No pending prompt at all: ⌃R on a highlighted desktop row is the
        // keyboard equivalent of the persistent Open <App> row button.
        // `.approvePermission` stays a no-op on purpose — permission rows must
        // never be opened by ⌃R (spec §5.4), even on a desktop host.
        guard let highlighted,
              sessionMonitor.resolvedAction(for: highlighted) == .none,
              let destination = SessionOpener.live.destination(for: highlighted),
              case .app = destination else { return }
        openFromShortcut(highlighted, destination: destination)
    }

    private func openFromShortcut(_ target: SessionState, destination: SessionOpenDestination) {
        Task { @MainActor in
            let opened = await SessionOpener.live.open(destination)
            if opened {
                viewModel.notchClose(restorePreviousApp: false)
            } else {
                DebugLog.shared.write(
                    "[notch] reply-shortcut open failed sessionId=\(target.sessionId) destination=\(destination)"
                )
            }
        }
    }

    private var hasArtworkThemeSource: Bool {
        musicManager.albumArt != nil && musicManager.hasArtworkGradient
    }

    private var notchAppearanceStyle: NotchAppearanceStyle {
        (NotchAppearanceStyle(rawValue: notchAppearanceStyleRaw) ?? .adaptiveArtwork)
            .resolvedForCurrentSystem
    }

    private var isArtworkAdaptiveBackgroundVisible: Bool {
        viewModel.status == .opened
            && musicManager.isVisible
            && notchAppearanceStyle == .adaptiveArtwork
            && hasArtworkThemeSource
    }

    private var expandedNotchTheme: ExpandedNotchTheme {
        let colors = musicManager.artworkGradient.map(Color.init(nsColor:))
        let useDarkForeground = perceivedBrightness(for: musicManager.artworkGradient) > 0.72

        return ExpandedNotchTheme(
            backgroundGradient: LinearGradient(
                colors: colors + [colors.last ?? .black],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            overlayColor: useDarkForeground ? Color.black.opacity(0.18) : Color.black.opacity(0.36),
            primaryText: useDarkForeground ? Color.black.opacity(0.82) : Color.white.opacity(0.96),
            secondaryText: useDarkForeground ? Color.black.opacity(0.58) : Color.white.opacity(0.62),
            separator: useDarkForeground ? Color.black.opacity(0.12) : Color.white.opacity(0.10),
            headerIcon: useDarkForeground ? Color.black.opacity(0.56) : Color.white.opacity(0.5)
        )
    }

    private var expandedPrimaryTextColor: Color {
        isArtworkAdaptiveBackgroundVisible ? expandedNotchTheme.primaryText : .white
    }

    private var expandedSecondaryTextColor: Color {
        isArtworkAdaptiveBackgroundVisible ? expandedNotchTheme.secondaryText : .white.opacity(0.4)
    }

    private var expandedSeparatorColor: Color {
        isArtworkAdaptiveBackgroundVisible ? expandedNotchTheme.separator : .white.opacity(0.08)
    }

    private var expandedHeaderIconColor: Color {
        isArtworkAdaptiveBackgroundVisible ? expandedNotchTheme.headerIcon : .white.opacity(0.4)
    }

    private var isExpandedLiquidGlassVisible: Bool {
        viewModel.status == .opened && notchAppearanceStyle == .liquidGlass
    }

    private var notchShadowColor: Color {
        if isExpandedLiquidGlassVisible {
            return Color.black.opacity(0.24)
        }

        return (viewModel.status == .opened || isHovering) ? .black.opacity(0.7) : .clear
    }

    private var notchShadowRadius: CGFloat {
        isExpandedLiquidGlassVisible ? 10 : 6
    }

    @ViewBuilder
    private var notchBackground: some View {
        let shape = NotchShape(
            topCornerRadius: viewModel.animatedTopCornerRadius,
            bottomCornerRadius: viewModel.animatedBottomCornerRadius
        )

        switch notchAppearanceStyle {
        case .liquidGlass where viewModel.status == .opened:
            liquidGlassBackground(in: shape)
        case .liquidGlass:
            pureBlackBackground(in: shape)
        case .adaptiveArtwork:
            if isArtworkAdaptiveBackgroundVisible {
                adaptiveArtworkBackground(in: shape)
            } else {
                pureBlackBackground(in: shape)
            }
        case .pureBlack:
            pureBlackBackground(in: shape)
        }
    }

    @ViewBuilder
    private func adaptiveArtworkBackground(in shape: NotchShape) -> some View {
        shape
            .fill(expandedNotchTheme.backgroundGradient)
            .overlay(
                RadialGradient(
                    colors: [
                        expandedNotchTheme.primaryText.opacity(0.08),
                        .clear
                    ],
                    center: .topLeading,
                    startRadius: 12,
                    endRadius: notchSize.width * 0.9
                )
            )
            .overlay(expandedNotchTheme.overlayColor)
            .clipShape(shape)
    }

    @ViewBuilder
    private func liquidGlassBackground(in shape: NotchShape) -> some View {
        if #available(macOS 26.0, *) {
#if compiler(>=6.2)
            shape
                .fill(Color.white.opacity(0.03))
                .glassEffect(.regular, in: shape)
                .overlay(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.14),
                            Color.white.opacity(0.035)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .clipShape(shape)
                )
                .overlay(shape.stroke(Color.white.opacity(0.22), lineWidth: 1))
#else
            legacyGlassBackground(in: shape)
#endif
        } else {
            pureBlackBackground(in: shape)
        }
    }

    private func legacyGlassBackground(in shape: NotchShape) -> some View {
        shape
            .fill(.regularMaterial)
            .overlay(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.12),
                        Color.white.opacity(0.03)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .clipShape(shape)
            )
            .overlay(shape.stroke(Color.white.opacity(0.18), lineWidth: 1))
    }

    private func pureBlackBackground(in shape: NotchShape) -> some View {
        shape.fill(Color.black)
    }

    private var showHeaderAgentActivity: Bool {
        !suppressesHeaderAgentActivity && (isProcessing || hasPendingPermission || hasWaitingForInput)
    }

    private var usesClosedVibeMode: Bool {
        vibeGlowEnabled && viewModel.status != .opened && isAnyProcessing
    }

    private var suppressesHeaderAgentActivity: Bool {
        vibeGlowEnabled
    }

    private var vibeGlowVisible: Bool {
        vibeGlowEnabled && viewModel.status == .closed && isAnyProcessing
    }

    private var musicGlowPresentationMode: MusicGlowPresentationMode {
        MusicGlowPresentationMode.resolve(
            isEdgeGlowEnabled: musicEdgeGlowEnabled,
            isAudioReactiveEnabled: musicAudioReactiveGlowEnabled,
            isPlaying: musicManager.playbackState.isPlaying,
            isAnalyzerRunning: musicAudioAnalyzer.isRunning,
            canPresentGlow: viewModel.status == .closed && !vibeGlowVisible,
            isFadingOut: musicAudioAnalyzer.isFadingOut
        )
    }

    @State private var breathingOpacity: CGFloat = 0.9

    @ViewBuilder
    private var edgeGlowOverlay: some View {
        if vibeGlowVisible {
            VibeSurroundGlow(
                topCornerRadius: viewModel.animatedTopCornerRadius,
                bottomCornerRadius: viewModel.animatedBottomCornerRadius
            )
        } else if musicGlowPresentationMode != .hidden {
            let glowColors = musicManager.edgeGlowGradient.map(Color.init(nsColor:))
            let glowGradient = LinearGradient(colors: glowColors, startPoint: .leading, endPoint: .trailing)

            let edgeShape = NotchBottomEdge(
                topCornerRadius: viewModel.animatedTopCornerRadius,
                bottomCornerRadius: viewModel.animatedBottomCornerRadius
            )

            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: musicGlowPresentationMode != .reactive)) { _ in
                edgeShape
                .trim(from: 0, to: 1)
                .stroke(glowGradient, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .blur(radius: 6)
                .opacity(musicGlowOpacity)
            }
                .task(id: musicGlowPresentationMode) {
                    guard musicGlowPresentationMode == .simulated else { return }
                    while !Task.isCancelled {
                        do {
                            try await Task.sleep(nanoseconds: 1_500_000_000)
                        } catch {
                            return
                        }
                        withAnimation(.easeInOut(duration: 1.5)) {
                            breathingOpacity = 0.15
                        }
                        do {
                            try await Task.sleep(nanoseconds: 1_500_000_000)
                        } catch {
                            return
                        }
                        withAnimation(.easeInOut(duration: 1.5)) {
                            breathingOpacity = 1.0
                        }
                    }
                }
        }
    }

    private var musicGlowOpacity: Double {
        guard musicGlowPresentationMode == .reactive else {
            return musicGlowPresentationMode == .simulated
                ? Double(breathingOpacity * 0.75)
                : 0
        }

        // The appearance composes the ambient floor after the accent visibility
        // curve. Geometry, album colors, blur, and peak opacity stay unchanged.
        return musicAudioAnalyzer.glowOpacity
    }

    @ViewBuilder
    private var panel: some View {
        notchLayout
            .frame(
                maxWidth: viewModel.status == .opened ? notchSize.width : nil,
                alignment: .top
            )
            .padding(
                .horizontal,
                viewModel.status == .opened
                    ? cornerRadiusInsets.opened.top
                    : cornerRadiusInsets.closed.bottom
            )
            .padding([.horizontal, .bottom], viewModel.status == .opened ? 12 : 0)
            .background {
                notchBackground
            }
            .clipShape(NotchShape(
                topCornerRadius: viewModel.animatedTopCornerRadius,
                bottomCornerRadius: viewModel.animatedBottomCornerRadius
            ))
            .overlay(edgeGlowOverlay)
            .shadow(
                color: notchShadowColor,
                radius: notchShadowRadius
            )
            .frame(
                maxWidth: viewModel.status == .opened ? notchSize.width : nil,
                maxHeight: viewModel.status == .opened ? notchSize.height : nil,
                alignment: .top
            )
            // Panel animation contract — single source of truth.
            //
            // Every `.animation(_, value:)` on the panel lives in
            // `panelAnimationContract(...)` so we can't accidentally
            // introduce a curve mismatch with the picker's frame
            // animation (which uses `.settingsExpand`). Adding a
            // new panel state animation? Extend `PanelAnimationInputs`
            // and the modifier — do NOT inline another `.animation`
            // call here.
            //
            // History: docs/debug/2026-06-22-settings-page-scrollbar-flash.md
            // Regression (Release 1.3.1): docs/debug/2026-06-30-appearance-style-scrollbar-regression.md
            .panelAnimationContract(
                inputs: PanelAnimationInputs(
                    notchSize: notchSize,
                    status: viewModel.status,
                    expandingActivity: activityCoordinator.expandingActivity,
                    hasPendingPermission: hasPendingPermission,
                    hasWaitingForInput: hasWaitingForInput,
                    showMusicActivity: showMusicActivity,
                    vibeGlowEnabled: vibeGlowEnabled,
                    notchAppearanceStyleRaw: notchAppearanceStyleRaw,
                    artworkData: musicManager.playbackState.artworkData,
                    isBouncing: isBouncing
                ),
                openAnimation: openAnimation,
                closeAnimation: closeAnimation
            )
            .onChange(of: notchAppearanceStyleRaw) { oldValue, newValue in
                // Appearance style changed; panel may need to resize.
            }
            .onChange(of: notchSize) { oldValue, newValue in
                // DIAGNOSTIC: log panel size changes to correlate with scrollbar visibility
                DebugLog.shared.write("[notch-size] h:\(String(format: "%.1f", oldValue.height))→\(String(format: "%.1f", newValue.height)) w:\(String(format: "%.1f", oldValue.width))→\(String(format: "%.1f", newValue.width)) status=\(viewModel.status)")
            }
            .contentShape(Rectangle())
            .onHover { hovering in
                withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
                    isHovering = hovering
                }
            }
            .onTapGesture {
                if viewModel.status != .opened {
                    // Don't re-open if we just closed due to clicking the notch area.
                    // The NSEvent monitor fires first and already handled the close;
                    // without this guard the SwiftUI gesture would immediately re-open.
                    if let closedAt = viewModel.closedByTapAt,
                       Date().timeIntervalSince(closedAt) < 0.2 {
                        return
                    }
                    handleNotchTap()
                }
            }
    }

    @ViewBuilder
    private var notchLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header row - always present, contains crab and spinner that persist across states
            headerRow
                .frame(height: max(24, closedNotchSize.height))

            // Peek notification — part of the notch's black body (like
            // boringNotch): the shape grows downward instead of showing a
            // detached capsule. Closed state only.
            if activityCoordinator.peekNotification.show && viewModel.status == .closed {
                peekNotificationView
                    .transition(.opacity)
            }

            // Main content only when opened
            if viewModel.status == .opened {
                contentView
                    .frame(width: notchSize.width - 24) // Fixed width to prevent reflow
                    .compositingGroup() // Flatten content before transition effects to prevent layer interleaving artifacts
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.8, anchor: .top)
                                .combined(with: .opacity)
                                .animation(.smooth(duration: 0.35)),
                            removal: .opacity.animation(.easeOut(duration: 0.15))
                        )
                    )
            }
        }
    }

    // MARK: - Header Row (persists across states)

    @ViewBuilder
    private var headerRow: some View {
        if showCompactQuestionChip {
            CompactQuestionActivityView(
                sessionMonitor: sessionMonitor,
                onTap: {
                    if let s = latestAnswerableQuestionSession() {
                        enterQuestionPanel(for: s)
                    }
                }
            )
            .frame(width: closedContentWidth, height: closedNotchSize.height, alignment: .leading)
            .frame(height: closedNotchSize.height)
        } else if showCompactMusicActivity {
            CompactMusicActivityView(
                musicManager: musicManager,
                realSpectrumLevels: musicAudioReactiveGlowEnabled && musicAudioAnalyzer.isRunning
                    ? musicAudioAnalyzer.realSpectrumLevels
                    : nil
            )
                .frame(width: closedContentWidth, height: closedNotchSize.height, alignment: .leading)
                .frame(height: closedNotchSize.height)
        } else {
            HStack(spacing: 0) {
                if showHeaderAgentActivity {
                    HStack(spacing: 4) {
                        // Stacked "peek" of working-agent icons. When
                        // multiple agents are processing simultaneously,
                        // the `displayOrder` starts at `carouselFront`
                        // and rotates every 2s. The leftmost icon (front)
                        // is fully visible; the others peek out ~8.3pt to
                        // the right, sorted by priority from the front.
                        // Each icon's own pulse/movement animation is
                        // independent (Claude legs, Codex glow,
                        // OpenCode squish, Cursor highlight pulse), so
                        // the stack reads as alive on its own.
                        if !activeProcessingProviders.isEmpty {
                            ZStack(alignment: .leading) {
                                ForEach(Array(displayOrder.enumerated()), id: \.element) { index, provider in
                                    let isFront = index == 0
                                    AgentIcon(
                                        provider: provider,
                                        size: 16,
                                        color: SessionLoadingStyle.tint(for: provider),
                                        animate: true
                                    )
                                    .padding(1)
                                    .scaleEffect(isFront ? 1.0 : 0.85, anchor: .center)
                                    .opacity(isFront ? 1.0 : 0.55)
                                    .offset(x: CGFloat(index) * 11)
                                    .zIndex(Double(displayOrder.count - index))
                                    .animation(.smooth(duration: 0.5), value: isFront)
                                }
                            }
                            .matchedGeometryEffect(id: "agent-icons", in: activityNamespace, isSource: showHeaderAgentActivity)
                            .animation(.smooth(duration: 0.5), value: displayOrder)
                            // Rotate the carousel front every 2s so each
                            // working agent gets a turn. No-op when ≤1
                            // provider (the stack is just one icon).
                            .onReceive(carouselTimer) { _ in
                                // TODO(progress): carousel front/back
                                // animation tuning still in progress.
                                // Debug logs kept until rotation is
                                // confirmed working as intended across
                                // all multi-agent scenarios. See PROGRESS.md.
                                let active = activeProcessingProviders
                                let activeDesc = active.map { $0.rawValue }.joined(separator: ",")
                                DebugLog.shared.write("[carousel] tick active=[\(activeDesc)] count=\(active.count) currentFront=\(carouselFront?.rawValue ?? "nil")")
                                guard active.count > 1 else { return }
                                // If the cached front is no longer in the
                                // active set (provider stopped since last
                                // tick), reset to the current first active
                                // provider. Without this, the carousel
                                // gets stuck because firstIndex(of:) returns
                                // nil forever and we never advance.
                                let resolvedFront: SessionProvider = {
                                    if let f = carouselFront, active.contains(f) {
                                        return f
                                    }
                                    let reset = active.first!
                                    DebugLog.shared.write("[carousel] stale front reset → \(reset.rawValue)")
                                    carouselFront = reset
                                    return reset
                                }()
                                guard let i = active.firstIndex(of: resolvedFront) else {
                                    DebugLog.shared.write("[carousel] resolvedFront missing post-reset, skip")
                                    return
                                }
                                let next = active[(i + 1) % active.count]
                                DebugLog.shared.write("[carousel] rotating front \(resolvedFront.rawValue) → \(next.rawValue)")
                                withAnimation(.easeInOut(duration: 0.5)) {
                                    carouselFront = next
                                }
                            }
                        }

                        if hasPendingPermission {
                            let pendingProvider: SessionProvider = {
                                switch activePendingPermissionActivityType ?? .none {
                                case .codex: return .codex
                                case .opencode: return .opencode
                                case .cursor: return .cursor
                                case .antigravity: return .antigravity
                                case .trae: return .trae
                                case .workbuddy: return .workbuddy
                                case .minimax: return .minimax
                                case .claude, .none: return .claude
                                }
                            }()
                            ApprovalAlertIcon(size: 16, color: SessionLoadingStyle.tint(for: pendingProvider))
                                .padding(1)
                                .matchedGeometryEffect(id: "status-indicator", in: activityNamespace, isSource: showHeaderAgentActivity)
                        }
                    }
                }

                if viewModel.status == .opened {
                    openedHeaderContent
                } else if !showHeaderAgentActivity {
                    Spacer()
                } else {
                    Spacer()
                        .background(Color.black)
                }

                if showHeaderAgentActivity {
                    if isProcessing || hasPendingPermission {
                        // Spinner follows the carousel front. When the
                        // front rotates, the spinner color animates to
                        // the next provider's tint (via .animation(value:)
                        // on the color binding).
                        //
                        // Ignore carouselFront if it points to a provider
                        // that's no longer processing (e.g. OpenCode
                        // stopped but carouselFront still cached .opencode) —
                        // fall through to activeProcessingProviders.first
                        // so the spinner switches to Claude immediately.
                        let active = activeProcessingProviders
                        let spinnerProvider: SessionProvider = {
                            if let f = carouselFront, active.contains(f) { return f }
                            return active.first ?? closedActivityProvider
                        }()
                        let spinnerColor = SessionLoadingStyle.tint(for: spinnerProvider)
                        ProcessingSpinner(color: spinnerColor)
                            .animation(.easeInOut(duration: 0.5), value: spinnerProvider)
                            .matchedGeometryEffect(id: "spinner", in: activityNamespace, isSource: showHeaderAgentActivity)
                    } else if hasWaitingForInput {
                        ReadyForInputIndicatorIcon(size: 14, color: TerminalColors.green)
                            .padding(1)
                            .matchedGeometryEffect(id: "spinner", in: activityNamespace, isSource: showHeaderAgentActivity)
                    }
                }
            }
            .padding(.horizontal, 7)
            .frame(width: viewModel.status == .opened ? nil : closedContentWidth + (isBouncing ? 16 : 0))
            .frame(height: closedNotchSize.height)
        }
    }

    // MARK: - Opened Header Content

    @ViewBuilder
    private var openedHeaderContent: some View {
        HStack(spacing: 12) {
            Spacer()

            // Menu toggle
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    viewModel.toggleMenu()
                    if viewModel.contentType == .menu {
                        updateManager.markUpdateSeen()
                    }
                }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: viewModel.contentType == .menu ? "xmark" : "line.3.horizontal")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(expandedHeaderIconColor)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())

                    // Green dot for unseen update
                    if updateManager.hasUnseenUpdate && viewModel.contentType != .menu {
                        Circle()
                            .fill(TerminalColors.green)
                            .frame(width: 6, height: 6)
                            .offset(x: -2, y: 2)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Content View (Opened State)

    @ViewBuilder
    private var contentView: some View {
        Group {
            switch viewModel.contentType {
            case .instances:
                SessionListView(
                    sessionMonitor: sessionMonitor,
                    viewModel: viewModel,
                    musicManager: musicManager,
                    performanceMonitor: performanceMonitor,
                    isPerformanceMonitorEnabled: performanceMonitorEnabled
                )
            case .menu:
                NotchMenuView(
                    viewModel: viewModel,
                    primaryTextColor: expandedPrimaryTextColor,
                    secondaryTextColor: expandedSecondaryTextColor,
                    separatorColor: expandedSeparatorColor
                )
            case .shortcuts:
                ShortcutSettingsView(
                    viewModel: viewModel,
                    primaryTextColor: expandedPrimaryTextColor,
                    secondaryTextColor: expandedSecondaryTextColor,
                    separatorColor: expandedSeparatorColor
                )
            case .agents:
                AgentSettingsView(
                    sessionMonitor: sessionMonitor,
                    viewModel: viewModel,
                    primaryTextColor: expandedPrimaryTextColor,
                    secondaryTextColor: expandedSecondaryTextColor,
                    separatorColor: expandedSeparatorColor
                )
            case .performanceSettings:
                PerformanceSettingsView(
                    viewModel: viewModel,
                    primaryTextColor: expandedPrimaryTextColor,
                    secondaryTextColor: expandedSecondaryTextColor,
                    separatorColor: expandedSeparatorColor
                )
            case .betaFeatures:
                BetaFeaturesSettingsView(
                    viewModel: viewModel,
                    primaryTextColor: expandedPrimaryTextColor,
                    secondaryTextColor: expandedSecondaryTextColor,
                    separatorColor: expandedSeparatorColor,
                    musicBundleIdentifier: musicManager.playbackState.bundleIdentifier
                )
            case .performance(let section):
                PerformanceDetailView(
                    viewModel: viewModel,
                    monitor: performanceMonitor,
                    section: section,
                    primaryTextColor: expandedPrimaryTextColor,
                    secondaryTextColor: expandedSecondaryTextColor,
                    separatorColor: expandedSeparatorColor
                )
            case .chat(let session):
                ChatView(
                    sessionId: session.sessionId,
                    initialSession: session,
                    sessionMonitor: sessionMonitor,
                    viewModel: viewModel,
                    primaryTextColor: expandedPrimaryTextColor,
                    secondaryTextColor: expandedSecondaryTextColor
                )
            case .question(let snapshot):
                let resolvedSession = QuestionPanelLiveState.liveSession(
                    for: snapshot.sessionId,
                    in: sessionMonitor.instances
                ) ?? snapshot
                QuestionPanelView(
                    sessionId: snapshot.sessionId,
                    initialSession: resolvedSession,
                    sessionMonitor: sessionMonitor,
                    replyProvider: try? QuestionReplyProviderRegistry.shared.provider(for: resolvedSession),
                    viewModel: viewModel,
                    onClose: { viewModel.navigateBack() }
                )
                .id(snapshot.sessionId)
                // Question panel sizes to its content.  The ViewModel's
                // openedSize.question uses questionContentHeight() which
                // is computed from the actual question data (option count,
                // custom-input flag), so the window height already matches
                // the content — no maxHeight frame needed.  When options
                // overflow, the ScrollView inside QuestionPanelView scrolls
                // within the panel's natural height.  Removing the frame
                // prevents the VStack from forcing the panel to fill the
                // full notchSize.height allocation when content is short.
            }
        }
        .frame(width: notchSize.width - 24) // Fixed width to prevent text reflow
        // Removed .id() - was causing view recreation and performance issues
    }

    private func perceivedBrightness(for colors: [NSColor]) -> CGFloat {
        let samples = colors.compactMap { $0.usingColorSpace(.deviceRGB) }
        guard !samples.isEmpty else { return 0 }

        let total = samples.reduce(CGFloat.zero) { partialResult, color in
            partialResult + ((color.redComponent * 0.299) + (color.greenComponent * 0.587) + (color.blueComponent * 0.114))
        }

        return total / CGFloat(samples.count)
    }

    private func syncInstancesPageLayoutState() {
        let sessionCount = sessionMonitor.instances.count
        let hasSessions = sessionCount > 0
        let showsMusic = musicManager.isVisible

        viewModel.instancesPageHasSessions = hasSessions
        viewModel.instancesPageSessionCount = sessionCount
        viewModel.instancesPageShowsPerformance = performanceMonitorEnabled
        viewModel.instancesPageShowsMusic = showsMusic
    }

    private func syncMusicAudioAnalysis() {
        let playback = musicManager.playbackState
        musicAudioAnalyzer.sync(
            enabled: MusicGlowPresentationMode.shouldAnalyzeAudio(
                isEdgeGlowEnabled: musicEdgeGlowEnabled,
                isAudioReactiveEnabled: musicAudioReactiveGlowEnabled,
                isPlaying: playback.isPlaying
            ),
            isPlaying: playback.isPlaying,
            bundleIdentifier: playback.bundleIdentifier,
            title: playback.title,
            artist: playback.artist
        )
    }

    // MARK: - Event Handlers

    private func handleProcessingChange() {
        if isAnyProcessing || hasPendingPermission {
            let activityType = activePendingPermissionActivityType ?? activeProcessingActivityType ?? .claude
            activityCoordinator.showActivity(type: activityType)
            isVisible = true
        } else if showMusicActivity {
            activityCoordinator.hideActivity()
            isVisible = true
        } else if hasWaitingForInput {
            // Keep visible for waiting-for-input but hide the processing spinner
            activityCoordinator.hideActivity()
            isVisible = true
        } else {
            // Hide activity when done
            activityCoordinator.hideActivity()

            // Delay hiding the notch until animation completes
            // Don't hide on non-notched devices - users need a visible target
            if viewModel.status == .closed && viewModel.hasPhysicalNotch && !vibeGlowVisible {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if !vibeGlowVisible && !isAnyProcessing && !hasPendingPermission && !hasWaitingForInput && !activityCoordinator.peekNotification.show && viewModel.status == .closed {
                        isVisible = false
                    }
                }
            }
        }
    }

    private func handleNotchTap() {
        viewModel.handleNotchTap()
    }

    private func handleStatusChange(from oldStatus: NotchStatus, to newStatus: NotchStatus) {
        switch newStatus {
        case .opened, .popping:
            // Peek content is only rendered while closed. Drop it (and the
            // live cursor) so reopening the panel doesn't revive a stale one.
            clearLiveAgentPeekState()
            activityCoordinator.hidePeek()
            // A pending grace-window expansion must not reopen the panel
            // after the user already opened and dismissed it.
            permissionAutoExpandTask?.cancel()
            permissionAutoExpandTask = nil
            permissionAutoExpandDeadline = nil
            isVisible = true
            // Clear waiting-for-input timestamps only when manually opened (user acknowledged)
            if viewModel.openReason == .click || viewModel.openReason == .hover {
                waitingForInputTimestamps.removeAll()
            }
        case .closed:
            // Don't hide on non-notched devices - users need a visible target
            guard viewModel.hasPhysicalNotch else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if viewModel.status == .closed && !vibeGlowVisible && !isAnyProcessing && !hasPendingPermission && !hasWaitingForInput && !showMusicActivity && !activityCoordinator.expandingActivity.show && !activityCoordinator.peekNotification.show {
                    isVisible = false
                }
            }
        }
    }

    private func syncVisibilityForVibeGlow() {
        if vibeGlowVisible {
            isVisible = true
        } else if viewModel.status == .closed &&
                    viewModel.hasPhysicalNotch &&
                    !isAnyProcessing &&
                    !hasPendingPermission &&
                    !hasWaitingForInput &&
                    !showMusicActivity &&
                    !activityCoordinator.expandingActivity.show &&
                    !activityCoordinator.peekNotification.show {
            isVisible = false
        }
    }

    private func handlePendingSessionsChange(_ sessions: [SessionState]) {
        let currentIds = Set(sessions.map { $0.stableId })
        let newPendingIds = currentIds.subtracting(previousPendingIds)

        if !newPendingIds.isEmpty && viewModel.status == .closed {
            // Permission auto-expand: a session that newly entered
            // `.waitingForApproval` / `.waitingForTerminalApproval` →
            // open the notch and land on its chat view so the user can
            // approve/reject without hunting for the right session.
            // Unlike question auto-expand (which lets the user keep
            // typing in the terminal), permission needs an explicit
            // click/keystroke — so we always steal focus here, even if
            // a terminal is visible on the current space. Questions are
            // excluded (handleWaitingForInputChange owns that path).
            //
            // Automated runners (e.g. agent-ex) reply `once` within a few
            // milliseconds, so expanding on the raw event would flash the
            // notch for a request that is already gone. Schedule a short
            // grace period and re-validate against live session state.
            schedulePermissionAutoExpand()
        }

        previousPendingIds = currentIds
    }

    /// Deferred permission auto-expand. Requests answered inside the grace
    /// period (automated permission runners reply in 3-5ms) never steal
    /// focus; requests still pending after it open the notch as before.
    /// Live state is re-read when the timer fires, so a newer request
    /// cancelling the timer cannot strand an earlier session that is still
    /// waiting for approval.
    private func schedulePermissionAutoExpand() {
        // Every request gets at least its own 250ms grace window: later
        // requests push the deadline out, earlier ones never pull it in.
        // Otherwise a request arriving right as a resolved request's timer
        // fires would open with almost no grace and flash the notch.
        let desired = Date().addingTimeInterval(0.25)
        let deadline = max(permissionAutoExpandDeadline ?? desired, desired)
        permissionAutoExpandDeadline = deadline
        permissionAutoExpandTask?.cancel()
        permissionAutoExpandTask = Task { @MainActor in
            let delay = deadline.timeIntervalSinceNow
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            // A superseded task must not expand after a newer one took over.
            guard !Task.isCancelled else { return }
            permissionAutoExpandDeadline = nil
            guard viewModel.status == .closed else { return }
            let pending = sessionMonitor.instances.filter {
                $0.phase.isWaitingForApproval || $0.phase.isWaitingForTerminalApproval
            }
            guard let liveSession = pending.max(by: { $0.lastActivity < $1.lastActivity }) else { return }

            if !isCurrentlyViewingWaitingChat && !isAlreadyShowingPermissionChat(for: liveSession) {
                viewModel.notchOpen(reason: .notification)
                viewModel.pushTo(.chat(liveSession))
            } else {
                viewModel.notchOpen(reason: .notification)
            }
        }
    }

    /// Idempotency guard for permission auto-expand: if the notch is
    /// already open and showing the chat view for THIS session, a
    /// repeat change event must not push a duplicate `.chat` onto the
    /// nav stack.
    private func isAlreadyShowingPermissionChat(for session: SessionState) -> Bool {
        guard viewModel.status == .opened, case .chat(let current) = viewModel.contentType else {
            return false
        }
        return current.sessionId == session.sessionId
    }

    private func handleWaitingForInputChange(_ instances: [SessionState]) {
        let displayDuration: TimeInterval = 30
        let now = Date()

        // Get sessions that are now waiting for user action.
        let waitingForInputSessions = instances.filter {
            $0.phase == .waitingForInput || $0.phase.isWaitingForTerminalApproval
        }
        let currentIds = Set(waitingForInputSessions.map { $0.stableId })
        let newWaitingIds = currentIds.subtracting(previousWaitingForInputIds)

        // Track timestamps for newly waiting sessions
        for session in waitingForInputSessions where newWaitingIds.contains(session.stableId) {
            waitingForInputTimestamps[session.stableId] = now
        }

        // Track synthetic completion notifications for providers that keep a
        // short completed marker in the active session list.
        let completionMarkerSessions = instances.filter {
            ($0.provider == .cursor || $0.provider == .antigravity || $0.provider == .trae || $0.provider == .workbuddy || $0.provider == .minimax) && $0.completionNotificationAt != nil
        }
        var currentCompletionMarkers: [String: Date] = [:]
        var newCompletionSessions: [SessionState] = []

        for session in completionMarkerSessions {
            guard let completionAt = session.completionNotificationAt else { continue }
            currentCompletionMarkers[session.stableId] = completionAt

            if previousCompletionNotificationMarkers[session.stableId] != completionAt {
                waitingForInputTimestamps[session.stableId] = completionAt
                newCompletionSessions.append(session)
            }
        }

        let activeTimestampIds = currentIds.union(currentCompletionMarkers.keys)

        // Clean up timestamps for sessions that no longer qualify or have expired.
        for (stableId, enteredAt) in waitingForInputTimestamps {
            let isStillActive = activeTimestampIds.contains(stableId)
            let isStillVisible = now.timeIntervalSince(enteredAt) < displayDuration
            if !isStillActive || !isStillVisible {
                waitingForInputTimestamps.removeValue(forKey: stableId)
            }
        }

        let newlyWaitingSessions = waitingForInputSessions.filter { newWaitingIds.contains($0.stableId) }
        let newlyCompletedSessions = newlyWaitingSessions + newCompletionSessions

        // Sessions answerable right now that were not answerable on the previous
        // pass. A 1.x question can arrive in two events (waiting state first,
        // `requestId` + options later), and only the second one is answerable.
        let answerableQuestionSessions = instances.filter { canEnterQuestion($0) }
        let newlyAnswerableIds = Set(answerableQuestionSessions.map(\.stableId))
            .subtracting(previousAnswerableQuestionIds)

        // Bounce the notch when a session newly enters waiting-for-input or emits a completion marker.
        if !newlyCompletedSessions.isEmpty {
            let debugContext = newlyCompletedSessions
                .map { "provider=\($0.provider.rawValue) session=\($0.sessionId)" }
                .joined(separator: ",")
            playNotificationSoundIfNeeded(forPids: newlyCompletedSessions.map(\.pid), debugContext: debugContext)
            triggerNotificationBounce()
        }

        // Question auto-expand: a session carrying an actual AskUserQuestion
        // context → open notch + push question panel. Candidates are both the
        // newly-waiting sessions and any session that only just became
        // answerable. Skip if the user is already looking at a waiting chat.
        let questionCandidates = newlyWaitingSessions.filter { canEnterQuestion($0) }
            + answerableQuestionSessions.filter { newlyAnswerableIds.contains($0.stableId) }
        if let questionSession = questionCandidates.max(by: { $0.lastActivity < $1.lastActivity }),
           !isCurrentlyViewingWaitingChat,
           !isAlreadyShowingQuestion(for: questionSession) {
            enterQuestionPanel(for: questionSession)
        }

        if !newlyCompletedSessions.isEmpty {
            // Schedule hiding the checkmark after 30 seconds
            DispatchQueue.main.asyncAfter(deadline: .now() + displayDuration) { [self] in
                // Trigger a UI update to re-evaluate hasWaitingForInput
                handleProcessingChange()
            }

            // Show a peek when the completion would be hidden by the music card
            if let completed = newlyCompletedSessions
                .filter({ !$0.phase.isWaitingForApproval && !$0.phase.isWaitingForTerminalApproval })
                .max(by: { $0.lastActivity < $1.lastActivity }) {
                showAgentCompletionPeek(for: completed.provider, session: completed)
            }
        }

        previousWaitingForInputIds = currentIds
        previousAnswerableQuestionIds = Set(answerableQuestionSessions.map(\.stableId))
        previousCompletionNotificationMarkers = currentCompletionMarkers

        handleProcessingChange()
    }

    private func handleCompletionNotification(_ notification: SessionCompletionNotification) {
        let debugContext = "provider=\(notification.provider.rawValue) session=\(notification.sessionId)"
        DebugLog.shared.write("[notch-notification] completionReceived \(debugContext)")
        playNotificationSoundIfNeeded(forPids: [notification.pid], debugContext: debugContext)
        triggerNotificationBounce()
        // Permission prompts reuse the completion stream; they must not be
        // rendered as finished work with a green checkmark.
        let session = sessionMonitor.instances.first { $0.sessionId == notification.sessionId }
        guard session?.phase.isWaitingForApproval != true,
              session?.phase.isWaitingForTerminalApproval != true else { return }
        showAgentCompletionPeek(for: notification.provider, session: session)
    }

    private func playNotificationSoundIfNeeded(forPids pids: [Int?], debugContext: String) {
        guard AppSettings.notificationSound.soundName != nil else { return }

        Task {
            let shouldPlaySound = await shouldPlayNotificationSound(forPids: pids)
            if shouldPlaySound {
                await MainActor.run {
                    NotificationSoundPlayer.play(AppSettings.notificationSound)
                }
                DebugLog.shared.write("[notch-notification] soundPlayed \(debugContext)")
            } else {
                DebugLog.shared.write("[notch-notification] soundSkippedFocused \(debugContext)")
            }
        }
    }

    private func triggerNotificationBounce() {
        DispatchQueue.main.async {
            isBouncing = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                isBouncing = false
            }
        }
    }

    /// Returns true if ANY notifying session is not actively focused.
    private func shouldPlayNotificationSound(forPids pids: [Int?]) async -> Bool {
        for pid in pids {
            guard let pid else {
                // No PID means we can't check focus, assume not focused
                return true
            }

            let isFocused = await TerminalVisibilityDetector.isSessionFocused(sessionPid: pid)
            if !isFocused {
                return true
            }
        }

        return false
    }

    // MARK: - Peek Notification

    @ViewBuilder
    private var peekNotificationView: some View {
        let peek = activityCoordinator.peekNotification

        Group {
            if peek.type == .musicStatus {
                if showCompactMusicActivity {
                    // Music card already occupies the notch — show the
                    // progress instead of repeating title/artist.
                    musicProgressPeek
                } else {
                    // Music is hidden behind an agent — keep the compact music
                    // card's identity (artwork + spectrum) but lay title and
                    // artist on one line so two lines don't get cramped in 26pt.
                    peekMusicRow
                }
            } else {
                peekStatusRow(peek)
            }
        }
        .frame(width: closedContentWidth, height: 26)
        .allowsHitTesting(false)
    }

    private func peekStatusRow(_ peek: PeekNotification) -> some View {
        let additionalAgentCount = activeAgentCountBeyondPrimary(for: peek)
        return HStack(spacing: 6) {
            if let provider = peek.provider {
                AgentIcon(
                    provider: provider,
                    size: 12,
                    color: SessionLoadingStyle.tint(for: provider)
                )
                if additionalAgentCount > 0 {
                    Text("+\(additionalAgentCount)")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(.white.opacity(0.45))
                        .fixedSize()
                }
            } else {
                Image(systemName: peek.icon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(peekColor)
            }

            Text(peek.message)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.65))
                .lineLimit(1)
                .truncationMode(.tail)

            // Completion peek: agent icon on the left, finished marker on the
            // right (same green as the closed-state ready indicator).
            if peek.provider != nil, peek.icon == "checkmark.circle.fill" {
                Spacer(minLength: 4)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(TerminalColors.green)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `+N` badge count for the live agent peek: how many other agents are
    /// active besides the one being described. Completion peeks (no live
    /// cursor) never show it.
    private func activeAgentCountBeyondPrimary(for peek: PeekNotification) -> Int {
        guard livePeekCursor != nil, peek.provider != nil else { return 0 }
        return max(0, PeekStatusResolver.activeSessions(in: sessionMonitor.instances).count - 1)
    }

    /// Single-line variant of the compact music card for the peek row.
    /// Title truncates first, artist keeps its width when possible.
    private var peekMusicRow: some View {
        let state = musicManager.playbackState
        let title = nonEmptyText(state.title)
        let artist = nonEmptyText(state.artist)
        let primary = title ?? artist ?? "Now Playing"
        let secondary = (artist != nil && artist != primary) ? artist : nil

        return HStack(spacing: 7) {
            Group {
                if let image = musicManager.albumArt {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                }
            }
            .frame(width: 18, height: 18)
            .background(Color.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 4))

            HStack(spacing: 5) {
                Text(primary)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let secondary {
                    Text(secondary)
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 0)

            CompactAudioSpectrumView(
                isPlaying: state.isPlaying,
                gradientColors: musicManager.artworkGradient,
                realSpectrumLevels: musicAudioReactiveGlowEnabled && musicAudioAnalyzer.isRunning
                    ? musicAudioAnalyzer.realSpectrumLevels
                    : nil
            )
            .frame(width: 16, height: 12)
        }
        .padding(.horizontal, 7)
    }

    private func nonEmptyText(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var musicProgressPeek: some View {
        // The adapter only pushes `currentTime` when metadata changes, so the
        // raw value freezes between events. Project it from `lastUpdated` and
        // tick once per second to keep the bar moving while visible.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = projectedElapsedTime(at: context.date)
            let duration = max(0, musicManager.playbackState.duration)
            let fraction = duration > 0 ? min(max(elapsed / duration, 0), 1) : 0

            HStack(spacing: 8) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.15))

                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: waveformColors,
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(2, geometry.size.width * fraction))
                    }
                }
                .frame(height: 3)

                Text("\(formattedTime(elapsed)) / \(formattedTime(duration))")
                    .font(.system(size: 9, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(0.45))
                    .fixedSize()
            }
            // 7pt matches the compact music card's horizontal padding so the
            // bar starts at the artwork's left edge.
            .padding(.horizontal, 7)
        }
    }

    /// Colors used by the compact music card's spectrum, so the progress fill
    /// matches the live waveform.
    private var waveformColors: [Color] {
        let colors = musicManager.artworkGradient
        return colors.isEmpty ? [.white] : colors.map { Color(nsColor: $0) }
    }

    private func projectedElapsedTime(at date: Date) -> TimeInterval {
        let state = musicManager.playbackState
        guard state.duration > 0 else { return max(0, state.currentTime) }
        guard state.isPlaying else {
            return min(max(0, state.currentTime), state.duration)
        }

        let rate = state.playbackRate > 0 ? state.playbackRate : 1
        let delta = max(0, date.timeIntervalSince(state.lastUpdated))
        return min(state.duration, state.currentTime + delta * rate)
    }

    private func formattedTime(_ time: TimeInterval) -> String {
        guard time.isFinite, time > 0 else { return "0:00" }
        let total = Int(time.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private var peekColor: Color {
        switch activityCoordinator.peekNotification.type {
        case .agentStatus:
            return TerminalColors.green
        case .musicStatus:
            return Color(red: 0.8, green: 0.6, blue: 1.0)
        }
    }

    private func handlePeekNotificationChange() {
        if activityCoordinator.peekNotification.show {
            // Keep the notch window visible while the peek is on screen.
            isVisible = true
        } else {
            // Peek disappeared (manual dismiss or 3s auto-hide) — drop the
            // live cursor and visited set so the next ⌃⌘K starts over.
            clearLiveAgentPeekState()
            // Let the normal visibility rules decide whether the notch
            // should stay on screen.
            handleProcessingChange()
        }
    }

    private func handleTogglePeek() {
        // Live peek is showing → rotate to the next active agent; past the
        // tail closes the peek (and clears the cursor).
        if isLiveAgentPeek {
            guard let target = PeekStatusResolver.next(
                in: sessionMonitor.instances,
                shown: livePeekVisited
            ) else {
                hideLiveAgentPeek()
                return
            }
            showLiveAgentPeek(for: target.session)
            return
        }

        // Any temporary peek (music / completion / fallback) → dismiss.
        if activityCoordinator.peekNotification.show {
            activityCoordinator.hidePeek()
            return
        }

        // Playing music takes priority: the track is what gets covered while
        // an agent works, so the peek surfaces it first.
        if musicManager.isVisible, musicManager.playbackState.isPlaying {
            showMusicPeek()
            return
        }

        // No music playing: fall back to the live agent peek (with rotation
        // when several agents are active).
        if let target = PeekStatusResolver.current(in: sessionMonitor.instances, cursor: nil) {
            showLiveAgentPeek(for: target.session)
            return
        }

        showAgentStatusPeek()
    }

    private func showLiveAgentPeek(for session: SessionState) {
        guard viewModel.status == .closed else { return }
        livePeekCursor = session.stableId
        livePeekVisited.insert(session.stableId)
        activityCoordinator.showPeek(
            type: .agentStatus,
            message: PeekStatusResolver.liveLabel(session),
            icon: "cpu",
            duration: 3.0,
            persistent: false,
            provider: session.provider
        )
        startPeekRotation()
    }

    /// Auto-advance the live agent peek every 2s: show the next agent without a
    /// turn yet, and close the peek once all of them had one. Single agent
    /// sessions keep the plain 3s auto-hide (no rotation). Manual ⌃⌘K keeps
    /// working on the same visited set (it closes when nothing is left).
    private func advanceLiveAgentPeek() {
        guard isLiveAgentPeek, viewModel.status == .closed else { return }
        let instances = sessionMonitor.instances
        guard PeekStatusResolver.activeSessions(in: instances).count > 1 else { return }
        guard let target = PeekStatusResolver.next(in: instances, shown: livePeekVisited) else {
            hideLiveAgentPeek()
            return
        }
        showLiveAgentPeek(for: target.session)
    }

    /// Restart the 2s reading window. Called on every show (auto or manual) so
    /// the window is measured from when the session actually became visible;
    /// a global periodic tick could fire right after a manual advance and cut
    /// the first session down to a few milliseconds.
    private func startPeekRotation() {
        peekRotationTask?.cancel()
        peekRotationTask = Task { @MainActor in
            while !Task.isCancelled, isLiveAgentPeek {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, isLiveAgentPeek else { return }
                advanceLiveAgentPeek()
            }
        }
    }

    private func clearLiveAgentPeekState() {
        peekRotationTask?.cancel()
        peekRotationTask = nil
        livePeekCursor = nil
        livePeekVisited.removeAll()
    }

    /// Auto-advance the live agent peek on each 2s tick: show the next
    /// active agent, and close the peek once the tail is reached. Single
    /// agent sessions keep the plain 3s auto-hide (no rotation). Manual
    /// ⌃⌘K keeps working on the same cursor (it closes at the tail too).
    private func advanceLiveAgentPeek() {
        guard isLiveAgentPeek, viewModel.status == .closed else { return }
        let instances = sessionMonitor.instances
        guard PeekStatusResolver.activeSessions(in: instances).count > 1 else { return }
        guard let target = PeekStatusResolver.next(in: instances, cursor: livePeekCursor) else {
            hideLiveAgentPeek()
            return
        }
        showLiveAgentPeek(for: target.session)
    }

    private func hideLiveAgentPeek() {
        clearLiveAgentPeekState()
        activityCoordinator.hidePeek()
    }

    /// Keep the persistent live peek in sync while sessions change. Only
    /// writes when the rendered text/provider actually changed so frequent
    /// `lastActivity` publications don't trigger a text transition.
    private func refreshLiveAgentPeek(_ instances: [SessionState]) {
        guard isLiveAgentPeek else { return }
        guard let target = PeekStatusResolver.current(in: instances, cursor: livePeekCursor) else {
            hideLiveAgentPeek()
            return
        }
        if livePeekCursor != target.session.stableId {
            livePeekCursor = target.session.stableId
            // The previous session ended and the peek fell back to this one;
            // count it as shown so rotation does not resurface it later.
            livePeekVisited.insert(target.session.stableId)
        }
        let message = PeekStatusResolver.liveLabel(target.session)
        let provider = target.session.provider
        let peek = activityCoordinator.peekNotification
        guard peek.message != message || peek.provider != provider else { return }
        activityCoordinator.updateLiveAgentPeek(message: message, provider: provider)
    }

    private func showMusicPeek() {
        guard viewModel.status == .closed else { return }
        guard musicManager.isVisible else { return }

        let title = musicManager.playbackState.title
        let artist = musicManager.playbackState.artist
        let message: String
        if !title.isEmpty && !artist.isEmpty {
            message = "\(title) - \(artist)"
        } else if !title.isEmpty {
            message = title
        } else if !artist.isEmpty {
            message = artist
        } else {
            message = "Music"
        }

        activityCoordinator.showMusicStatusPeek(message: message, duration: 3.0)
    }

    private func showAgentStatusPeek() {
        guard viewModel.status == .closed else { return }
        let processing = isAnyProcessing
        let provider = activeProcessingProviders.first
        let message = processing ? "Agent running" : "Agent ready"
        let icon = processing ? "cpu" : "checkmark.circle.fill"
        activityCoordinator.showPeek(
            type: .agentStatus,
            message: message,
            icon: icon,
            duration: 2.0,
            provider: provider
        )
    }

    /// Show a small peek when a session finishes while its completion would
    /// otherwise be covered by the music card. The peek identifies the session
    /// (summary / project) rather than repeating the provider name — the
    /// leading AgentIcon already says which agent finished.
    private func showAgentCompletionPeek(for provider: SessionProvider, session: SessionState?) {
        // Peek state survives panel use (the view hides it while open), so a
        // completion created mid-panel would pop up after closing.
        guard viewModel.status == .closed else { return }
        guard !isLiveAgentPeek else { return }
        guard showMusicActivity else { return }
        activityCoordinator.showPeek(
            type: .agentStatus,
            message: completionLabel(for: session),
            icon: "checkmark.circle.fill",
            duration: 3.0,
            provider: provider
        )
    }

    private func completionLabel(for session: SessionState?) -> String {
        if let summary = usablePeekLabel(session?.conversationInfo.summary) {
            return summary
        }
        if let prompt = usablePeekLabel(session?.conversationInfo.firstUserMessage) {
            return prompt
        }
        if let project = usablePeekLabel(session?.projectName) {
            return project
        }
        return "Finished"
    }

    /// Trim and reject empty strings plus "/" — an unresolved project cwd
    /// would otherwise render as a bare slash in the completion peek.
    private func usablePeekLabel(_ raw: String?) -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text != "/" else { return nil }
        return text
    }

    /// Auto-peek the new track when the music card is hidden (e.g. an agent
    /// is working and the card yields to the activity indicator).
    private func handleTrackChange(from oldState: PlaybackState, to newState: PlaybackState) {
        guard !isLiveAgentPeek else { return }
        guard newState.isPlaying, newState.hasDisplayableContent else { return }
        guard isAnyProcessing, !showMusicActivity else { return }

        let newKey = "\(newState.title)|\(newState.artist)"
        let oldKey = "\(oldState.title)|\(oldState.artist)"
        guard newKey != oldKey else { return }

        showMusicPeek()
    }
}

private struct VibeSurroundGlow: View {
    let topCornerRadius: CGFloat
    let bottomCornerRadius: CGFloat

    private let cycleDuration: TimeInterval = 7.2
    private let innerGlowOffset: CGFloat = 3
    private let outerGlowOffset: CGFloat = 10
    private let colors: [Color] = [
        Color(red: 0.24, green: 0.82, blue: 1.00),
        Color(red: 0.76, green: 0.42, blue: 1.00),
        Color(red: 1.00, green: 0.42, blue: 0.68),
        Color(red: 0.34, green: 0.92, blue: 0.74),
        Color(red: 0.24, green: 0.82, blue: 1.00),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 3.5)) { timeline in
            let phase = timeline.date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: cycleDuration) / cycleDuration
            let startAngle = Angle.degrees(-phase * 360)
            let gradient = AngularGradient(
                colors: colors,
                center: .center,
                startAngle: startAngle,
                endAngle: startAngle + .degrees(360)
            )
            let outerGlowEdge = VibeSurroundEdge(
                topCornerRadius: topCornerRadius,
                bottomCornerRadius: bottomCornerRadius,
                outwardOffset: outerGlowOffset
            )
            let innerGlowEdge = VibeSurroundEdge(
                topCornerRadius: topCornerRadius,
                bottomCornerRadius: bottomCornerRadius,
                outwardOffset: innerGlowOffset
            )

            ZStack {
                outerGlowEdge
                    .stroke(
                        gradient,
                        style: StrokeStyle(lineWidth: 18, lineCap: .round, lineJoin: .round)
                    )
                    .blur(radius: 16)
                    .opacity(0.34)

                innerGlowEdge
                    .stroke(
                        gradient,
                        style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round)
                    )
                    .blur(radius: 4)
                    .opacity(0.56)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct VibeSurroundEdge: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    var outwardOffset: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let topY = rect.minY
        let bottomY = rect.maxY + outwardOffset
        let leftX = rect.minX + topCornerRadius - outwardOffset
        let rightX = rect.maxX - topCornerRadius + outwardOffset

        path.move(to: CGPoint(x: rect.maxX + outwardOffset, y: topY))
        path.addQuadCurve(
            to: CGPoint(x: rightX, y: topY + topCornerRadius),
            control: CGPoint(x: rightX, y: topY)
        )
        path.addLine(to: CGPoint(x: rightX, y: bottomY - bottomCornerRadius))
        path.addQuadCurve(
            to: CGPoint(x: rightX - bottomCornerRadius, y: bottomY),
            control: CGPoint(x: rightX, y: bottomY)
        )
        path.addLine(to: CGPoint(x: leftX + bottomCornerRadius, y: bottomY))
        path.addQuadCurve(
            to: CGPoint(x: leftX, y: bottomY - bottomCornerRadius),
            control: CGPoint(x: leftX, y: bottomY)
        )
        path.addLine(to: CGPoint(x: leftX, y: topY + topCornerRadius))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX - outwardOffset, y: topY),
            control: CGPoint(x: leftX, y: topY)
        )

        return path
    }
}
