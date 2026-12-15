//
//  NotchViewModel.swift
//  Nook
//
//  State management for the dynamic island
//

import AppKit
import Combine
import SwiftUI

enum NotchStatus: Equatable {
    case closed
    case opened
    case popping
}

enum NotchOpenReason {
    case click
    case hover
    case notification
    case boot
    case unknown
}

enum PerformanceSection: String, CaseIterable, Hashable {
    case overview
    case cpu
    case memory
    case battery
    case network

    var title: String {
        switch self {
        case .overview: return "Performance"
        case .cpu: return "CPU"
        case .memory: return "Memory"
        case .battery: return "Battery"
        case .network: return "Network"
        }
    }

    /// Static SF Symbol used in settings UI (battery icon is dynamic in live views).
    var settingsIcon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .battery: return "battery.100"
        case .network: return "antenna.radiowaves.left.and.right"
        }
    }

    /// All detail sections in fixed display order (excludes `.overview`).
    static var detailAll: [PerformanceSection] { [.cpu, .memory, .battery, .network] }
}

enum NotchContentType: Equatable {
    case instances
    case menu
    case shortcuts
    case agents
    case performanceSettings
    case betaFeatures
    case performance(PerformanceSection)
    case chat(SessionState)
    case question(SessionState)

    var id: String {
        switch self {
        case .instances: return "instances"
        case .menu: return "menu"
        case .shortcuts: return "shortcuts"
        case .agents: return "agents"
        case .performanceSettings: return "performanceSettings"
        case .betaFeatures: return "betaFeatures"
        case .performance(let section): return "performance-\(section.rawValue)"
        case .chat(let session): return "chat-\(session.sessionId)"
        case .question: return "question"
        }
    }
}

enum ChatScrollDirection {
    case up
    case down
    /// Vim-style page up (⌃B). Scrolls by viewport height with a small overlap.
    case pageUp
    /// Vim-style page down (⌃F). Scrolls by viewport height with a small overlap.
    case pageDown
    case bottom
}

@MainActor
class NotchViewModel: ObservableObject {
    /// Most recently initialized view model. WindowManager owns exactly one
    /// NotchWindowController (recreated on screen changes), so the latest init
    /// is always the active one. Weak so it never extends the view model's
    /// lifetime. Needed by service-side callers (question providers, notch
    /// auto-expand) that run outside the SwiftUI environment.
    // MARK: - Published State

    @Published var status: NotchStatus = .closed
    @Published var openReason: NotchOpenReason = .unknown
    @Published var contentType: NotchContentType = .instances
    @Published var isHovering: Bool = false
    @Published var instancesPageHasSessions: Bool = false
    @Published var instancesPageSessionCount: Int = 0
    @Published var instancesPageShowsPerformance: Bool = false
    @Published var instancesPageShowsMusic: Bool = false
    @Published var instancesPageRowHeight: CGFloat = 0
    @Published var instancesPagePerformanceRowHeight: CGFloat = 0
    @Published var instancesPageMusicCardHeight: CGFloat = 0
    @Published var animatedTopCornerRadius: CGFloat = 6
    @Published var animatedBottomCornerRadius: CGFloat = 12
    /// Extra width beyond device notch for closed state activity indicators (music, processing, etc.)
    @Published var closedNotchExpansionWidth: CGFloat = 0
    @Published var navigationStack: [NotchContentType] = []
    /// Index for keyboard-driven session selection in the instances view
    @Published var keyboardSelectedIndex: Int = -1
    /// Trigger to activate the currently keyboard-selected session
    @Published var keyboardActivateTrigger: UUID?
    /// Trigger to open the question panel for the currently keyboard-selected
    /// session (only effective when that session is in `.waitingForInput`).
    @Published var keyboardReplyTrigger: UUID?

    /// Focused row index for keyboard navigation on settings pages (menu, shortcuts).
    @Published var settingsFocusedIndex: Int = -1
    /// Live-measured content height of the menu VStack (via GeometryReader).
    @Published var menuContentHeight: CGFloat = 552
    /// Live-measured content height of the agents page VStack (via GeometryReader).
    /// Default is sized for the typical "all 3 providers installed, no picker" state so
    /// the panel doesn't have to grow on first appearance (which would briefly show a
    /// scrollbar while content overflows the still-shrinking frame).
    @Published var agentsContentHeight: CGFloat = 380
    /// Captured base height of the agents page (no picker expanded), as
    /// last measured by the GeometryReader. Persisted so navigation
    /// round-trips (agents → menu → agents) can reset `agentsContentHeight`
    /// back to the correct baseline instead of either defaulting to 380
    /// or carrying over the stale `+= expandedHeight` from the previous
    /// session. See `AgentSettingsView.onPreferenceChange`.
    @Published var agentsBaseHeight: CGFloat = 380
    /// Live-measured content height of the performance settings page VStack.
    /// Default covers the "Visible Metrics" row collapsed state.
    @Published var performanceSettingsContentHeight: CGFloat = 230
    /// Live-measured content heights of performance pages, keyed by section.
    @Published var performanceContentHeights: [PerformanceSection: CGFloat] = [:]

    // MARK: - Dependencies

    /// The app that was frontmost before Nook took focus (for restoring on close).
    private(set) var previousActiveApp: NSRunningApplication?

    // MARK: - Geometry

    let geometry: NotchGeometry
    let spacing: CGFloat = 12
    let hasPhysicalNotch: Bool

    var deviceNotchRect: CGRect { geometry.deviceNotchRect }
    var screenRect: CGRect { geometry.screenRect }
    var windowHeight: CGFloat { geometry.windowHeight }

    /// Bottom margin kept clear of the screen edge so the panel never
    /// bleeds into the dock / menu bar. The window itself is already
    /// sized to the usable area, but `geometry.windowHeight` is the
    /// hard upper bound on the panel — capping `openedSize.height` to
    /// it prevents the panel from being clipped on small screens (e.g.
    /// 13" MacBook) when the menu has a tall Sound picker expanded.
    private let panelBottomMargin: CGFloat = 16

    /// Dynamic opened size based on content type
    var openedSize: CGSize {
        switch contentType {
        case .chat:
            // Large size for chat view
            return CGSize(
                width: min(screenRect.width * 0.5, 600),
                height: 580
            )
        case .menu:
            // Height = compile-time-derived VStack content (sum of static
            // row layout + expanded picker heights, see PageLayout /
            // PickerLayout in SettingsPageLayout.swift) + header + 12pt
            // trailing gap. Panel maxHeight and ScrollView contentSize
            // are mathematically equal at every frame, so no buffer is
            // needed and the scrollbar never flashes.
            //
            // `panelBottomMargin` reserves clearance at the screen
            // bottom. On smaller screens (e.g. 13" MacBook, ~900pt
            // window) the Sound picker pushes the panel past the
            // window; without the cap the panel is clipped and the
            // OUTER ScrollView shows a permanent scrollbar. Capping
            // here keeps the panel inside the window — when content
            // overflows the cap, the outer scrollbar appears as
            // expected (`showsIndicators: true`).
            //
            // `settingsPageHeaderHeight(for:)` is the SINGLE source of
            // truth for the header height — see `SettingsPageLayout.swift`
            // for the full rationale and the 2026-07-06 `1pt overflow`
            // bug that motivated this helper. Do NOT inline
            // `max(24, geometry.deviceNotchRect.height)` here.
            let actualHeaderHeight = settingsPageHeaderHeight(for: geometry)
            let raw = menuContentHeight + actualHeaderHeight + 12
            let maxHeight = max(0, geometry.windowHeight - panelBottomMargin)
            return CGSize(
                width: min(screenRect.width * 0.4, 480),
                height: min(raw, maxHeight)
            )
        case .shortcuts:
            // Compile-time `PageLayout` matches the menu / agents /
            // performanceSettings pattern: panel height = sum of row
            // heights + dividers + VStack spacings + outer padding +
            // header + 12pt trailing gap (see `panelHeightForPage`).
            //
            // Previous hardcoded `480` (the "446 → 480" comment in the
            // old code) overshot the actual content by ~44pt — visible
            // as a blank band at the bottom of the panel. The `40pt`
            // estimate for `ShortcutRow` was wrong; structurally
            // `ShortcutRow` is identical to `MenuRow` (13pt label +
            // 12pt SF Symbol icon + 10/10 vertical padding → ~36pt
            // row), so it matches `menuRowHeight` exactly.
            //
            // `shortcutsItemCount` (1 Back + 7 actions + 1 Reset = 9)
            // is the SOI for the row count — see `shortcutsItemCount`
            // computed var below.
            let pageLayout = PageLayout(
                rowCount: shortcutsItemCount,
                dividerCount: 2
            )
            let raw = panelHeightForPage(
                pageLayout: pageLayout,
                expandedPickerHeights: [],
                geometry: geometry
            )
            let maxHeight = max(0, geometry.windowHeight - panelBottomMargin)
            return CGSize(
                width: min(screenRect.width * 0.4, 480),
                height: min(raw, maxHeight)
            )
        case .agents:
            let headerHeight = settingsPageHeaderHeight(for: geometry)
            let raw = agentsContentHeight + headerHeight + 12
            let maxHeight = max(0, geometry.windowHeight - panelBottomMargin)
            return CGSize(
                width: min(screenRect.width * 0.4, 480),
                height: min(raw, maxHeight)
            )
        case .performanceSettings:
            let headerHeight = settingsPageHeaderHeight(for: geometry)
            let raw = performanceSettingsContentHeight + headerHeight + 12
            let maxHeight = max(0, geometry.windowHeight - panelBottomMargin)
            return CGSize(
                width: min(screenRect.width * 0.4, 480),
                height: min(raw, maxHeight)
            )
        case .betaFeatures:
            let raw = panelHeightForPage(
                pageLayout: BetaFeaturesSettingsLayout.pageLayout,
                expandedPickerHeights: [],
                geometry: geometry
            )
            let maxHeight = max(0, geometry.windowHeight - panelBottomMargin)
            return CGSize(
                width: min(screenRect.width * 0.4, 480),
                height: min(raw, maxHeight)
            )
        case .performance(let section):
            return CGSize(
                width: min(screenRect.width * 0.4, 480),
                height: performanceHeight(for: section)
            )
        case .instances:
            return CGSize(
                width: min(screenRect.width * 0.4, 480),
                height: instancesPageOpenedHeight
            )
        case .question(let session):
            // Panel height driven by question data: back-row, title,
            // N option rows, divider, bottom action row.  Each option row
            // is a fixed-height HStack (circle 20pt + label + checkmark),
            // so the total is deterministic per question.  The panel
            // shrinks for few-option questions and caps at a maximum
            // when the option count grows.
            let headerHeight = settingsPageHeaderHeight(for: geometry)
            let contentHeight = questionContentHeight(session: session)
            let raw = contentHeight + headerHeight + 12
            let maxHeight = max(0, geometry.windowHeight - panelBottomMargin)
            return CGSize(
                width: min(screenRect.width * 0.4, 480),
                height: min(raw, maxHeight)
            )
        }
    }

    // MARK: - Animation

    var animation: Animation {
        .easeOut(duration: 0.25)
    }

    // MARK: - Private

    private var cancellables = Set<AnyCancellable>()
    private let events = EventMonitors.shared
    private var hoverTimer: DispatchWorkItem?
    /// Set when the notch is closing due to a click on the notch area,
    /// so the redundant SwiftUI onTapGesture can skip re-opening it.
    var closedByTapAt: Date?
    /// Suppresses the next mouseDown-triggered close (e.g. for alert buttons 
    /// that may be positioned outside the panel bounds).
    var suppressMouseDownClose: Bool = false


    private enum InstancesPageLayout {
        static let contentSpacing: CGFloat = 8
        static let targetVisibleRows: CGFloat = 3.2
        static let listRowSpacing: CGFloat = 2
        static let emptyStateHeight: CGFloat = 84
        static let emptyHeight: CGFloat = 112
        static let emptyHeightWithMusic: CGFloat = 228
        static let fallbackRowHeight: CGFloat = 58
        static let fallbackPerformanceRowHeight: CGFloat = 44
        static let fallbackMusicBlockHeight: CGFloat = emptyHeightWithMusic - emptyHeight
    }

    // MARK: - Initialization

    init(deviceNotchRect: CGRect, screenRect: CGRect, windowHeight: CGFloat, hasPhysicalNotch: Bool) {
        self.geometry = NotchGeometry(
            deviceNotchRect: deviceNotchRect,
            screenRect: screenRect,
            windowHeight: windowHeight
        )
        self.hasPhysicalNotch = hasPhysicalNotch
        setupEventHandlers()
    }

    private var instancesPageOpenedHeight: CGFloat {
        let chromeHeight = InstancesPageLayout.emptyHeight - InstancesPageLayout.emptyStateHeight
        let performanceBlockHeight: CGFloat = instancesPageShowsPerformance
            ? resolvedPerformanceRowHeight + InstancesPageLayout.contentSpacing
            : 0
        let musicBlockHeight: CGFloat = instancesPageShowsMusic
            ? resolvedMusicCardHeight + InstancesPageLayout.contentSpacing
            : 0

        let contentHeight: CGFloat
        if instancesPageSessionCount > 0 {
            contentHeight = listHeight(
                rowHeight: resolvedRowHeight,
                visibleRows: min(CGFloat(instancesPageSessionCount), InstancesPageLayout.targetVisibleRows)
            )
        } else {
            contentHeight = InstancesPageLayout.emptyStateHeight
        }

        return chromeHeight + performanceBlockHeight + musicBlockHeight + contentHeight
    }

    /// Compute the question-panel content height from the pending question
    /// data.  Each row has a deterministic height (derived from NSFont
    /// metrics), so the total is exact — no GeometryReader feedback loop
    /// needed.  The panel shrinks for few-option questions and caps when
    /// the option count grows large.
    private func questionContentHeight(session: SessionState) -> CGFloat {
        let questions = session.pendingQuestionContext?.questions ?? []
        guard !questions.isEmpty else { return 416 }

        // Back row: HStack { MenuRow (~35pt) + Spacer + pager chevrons (24pt) }
        // .padding(.vertical, 14) → HStack + 28pt
        let backRowHeight: CGFloat = 63
        // Divider after back row
        let backDividerHeight: CGFloat = 1
        // questionTitle: font 14pt semibold ≈ 17pt line height + spacing → ~30pt
        let questionTitleHeight: CGFloat = 30
        // Option row: circle 20×20 + label 11.5pt + padding(.vertical,6)×2 = 32pt
        let optionRowHeight: CGFloat = 32
        // Spacing between options in VStack(spacing: 4)
        let optionSpacing: CGFloat = 4
        // bottomActionRow: freeFormInput ~34pt or sendButton ~28pt
        let bottomRowHeight: CGFloat = 34
        // Inner dividers (thin lines)
        let innerDividerHeight: CGFloat = 1

        // Use the longest question's option count (panel must fit all
        // questions when the user paginates).
        let maxOptionCount = questions.map(\.options.count).max() ?? 0
        let optionsHeight = CGFloat(maxOptionCount) * optionRowHeight
            + max(0, CGFloat(maxOptionCount) - 1) * optionSpacing

        // content VStack (spacing: 12): title + divider + options + divider + bottom
        // 5 children → 4 gaps of 12pt = 48pt
        let contentVStackHeight = questionTitleHeight
            + innerDividerHeight
            + optionsHeight
            + innerDividerHeight
            + bottomRowHeight
            + 12 * 4

        // Back section + outer padding (.padding(.vertical, 14) → 28pt)
        return backRowHeight + backDividerHeight + contentVStackHeight + 28
    }

    private var resolvedRowHeight: CGFloat {
        max(instancesPageRowHeight, InstancesPageLayout.fallbackRowHeight)
    }

    private var resolvedMusicCardHeight: CGFloat {
        max(instancesPageMusicCardHeight, InstancesPageLayout.fallbackMusicBlockHeight - InstancesPageLayout.contentSpacing)
    }

    private var resolvedPerformanceRowHeight: CGFloat {
        max(instancesPagePerformanceRowHeight, InstancesPageLayout.fallbackPerformanceRowHeight)
    }

    private func performanceHeight(for section: PerformanceSection) -> CGFloat {
        let headerHeight = settingsPageHeaderHeight(for: geometry)
        let contentHeight = performanceContentHeights[section] ?? fallbackPerformanceContentHeight(for: section)
        return min(contentHeight + headerHeight + 12, 560)
    }

    private func fallbackPerformanceContentHeight(for section: PerformanceSection) -> CGFloat {
        let headerHeight = settingsPageHeaderHeight(for: geometry)
        let chromeHeight = headerHeight + 12

        switch section {
        case .overview:
            return 470 - chromeHeight
        case .cpu:
            return 500 - chromeHeight
        case .memory:
            return 560 - chromeHeight
        case .battery:
            return 450 - chromeHeight
        case .network:
            return 500 - chromeHeight
        }
    }

    func updatePerformanceContentHeight(_ height: CGFloat, for section: PerformanceSection) {
        let sanitizedHeight = max(0, height)
        if abs((performanceContentHeights[section] ?? 0) - sanitizedHeight) > 0.5 {
            performanceContentHeights[section] = sanitizedHeight
        }
    }

    private func listHeight(rowHeight: CGFloat, visibleRows: CGFloat) -> CGFloat {
        let clampedVisibleRows = max(0, visibleRows)
        let visibleRowsHeight = rowHeight * clampedVisibleRows
        let visibleSpacingCount = max(0, ceil(clampedVisibleRows) - 1)
        let spacingHeight = InstancesPageLayout.listRowSpacing * visibleSpacingCount
        return visibleRowsHeight + spacingHeight
    }

    // MARK: - Event Handling

    private func setupEventHandlers() {
        events.mouseLocation
            .throttle(for: .milliseconds(50), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] location in
                self?.handleMouseMove(location)
            }
            .store(in: &cancellables)

        events.mouseDown
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleMouseDown()
            }
            .store(in: &cancellables)
    }

    /// Whether we're in chat mode (sticky behavior)
    private var isInChatMode: Bool {
        if case .chat = contentType { return true }
        return false
    }

    /// The chat session we're viewing (persists across close/open)
    private var currentChatSession: SessionState?

    private func handleMouseMove(_ location: CGPoint) {
        let inNotch = geometry.isPointInNotch(location, expansionWidth: closedNotchExpansionWidth)
        let inOpened = status == .opened && geometry.isPointInOpenedPanel(location, size: openedSize)

        let newHovering = inNotch || inOpened

        // Only update if changed to prevent unnecessary re-renders
        guard newHovering != isHovering else { return }

        isHovering = newHovering

        // Cancel any pending hover timer
        hoverTimer?.cancel()
        hoverTimer = nil

        // Start hover timer to auto-expand after 0.8 seconds
        if isHovering && (status == .closed || status == .popping) {
            let workItem = DispatchWorkItem { [weak self] in
                guard let self = self, self.isHovering else { return }
                self.notchOpen(reason: .hover)
            }
            hoverTimer = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: workItem)
        }
    }

    private func handleMouseDown() {
        if suppressMouseDownClose {
            suppressMouseDownClose = false
            return
        }

        let location = NSEvent.mouseLocation

        switch status {
        case .opened:
            if geometry.isPointOutsidePanel(location, size: openedSize) {
                notchClose()
            } else if geometry.notchScreenRect.contains(location) {
                // Clicking notch while opened - only close if NOT in chat mode
                if !isInChatMode {
                    notchClose()
                    closedByTapAt = Date()
                }
            }
        case .closed, .popping:
            if geometry.isPointInNotch(location, expansionWidth: closedNotchExpansionWidth) {
                notchOpen(reason: .click)
            }
        }
    }

    // MARK: - Actions

    func notchOpen(reason: NotchOpenReason = .unknown) {
        openReason = reason

        // Clear stale keyboard activation signal to avoid re-trigger on view re-subscription
        keyboardActivateTrigger = nil
        keyboardReplyTrigger = nil

        // Save the frontmost app before we steal focus
        if reason != .notification, previousActiveApp == nil {
            previousActiveApp = NSWorkspace.shared.frontmostApplication
        }

        withAnimation(.spring(response: 0.42, dampingFraction: 0.8, blendDuration: 0)) {
            status = .opened
            animatedTopCornerRadius = 12
            animatedBottomCornerRadius = 24
        }

        // Don't restore chat on notification - show instances list instead
        if reason == .notification {
            currentChatSession = nil
            return
        }

        // Restore chat session if we had one open before
        if let chatSession = currentChatSession {
            // Avoid unnecessary updates if already showing this chat
            if case .chat(let current) = contentType, current.sessionId == chatSession.sessionId {
                return
            }
            contentType = .chat(chatSession)
        }
    }

    /// Close the notch.
    ///
    /// - Parameter restorePreviousApp: When `true`, reactivate the app that was
    ///   frontmost before Nook took focus. Pass `true` only when closing via
    ///   keyboard shortcut — mouse-click close must not yank focus back, since
    ///   the user just clicked into another app.
    ///
    /// `previousActiveApp` is cleared on every close so the next open captures
    /// fresh state (otherwise a stale reference could be restored later).
    func notchClose(restorePreviousApp: Bool = false) {
        // Save chat session before closing if in chat mode
        if case .chat(let session) = contentType {
            currentChatSession = session
        }
        navigationStack.removeAll()
        withAnimation(.spring(response: 0.45, dampingFraction: 1.0, blendDuration: 0)) {
            status = .closed
            animatedTopCornerRadius = 6
            animatedBottomCornerRadius = 12
        }
        contentType = .instances

        // Always clear captured reference, regardless of whether we restore —
        // mouse-close paths drop the focus but must not leave stale state for
        // a future shortcut close to pick up.
        let captured = previousActiveApp
        previousActiveApp = nil
        if restorePreviousApp, let app = captured {
            app.activate(options: [])
        }
    }

    func notchPop() {
        guard status == .closed else { return }
        status = .popping
    }

    func notchUnpop() {
        guard status == .popping else { return }
        status = .closed
    }

    func toggleMenu() {
        // See `pushTo` — same reset applies when leaving agents via
        // the menu toggle (top-left chevron/xmark).
        if self.contentType == .agents {
            agentsClaudeDirPickerExpanded = false
            agentsContentHeight = agentsBaseHeight
        }
        // Same stale-UUID clear as `exitChat`/`navigateBack` — SessionListView
        // re-subscribes on remount and @Published would replay it.
        keyboardActivateTrigger = nil
        keyboardReplyTrigger = nil
        contentType = contentType == .menu ? .instances : .menu
    }

    /// Mouse click on the closed notch — restore chat if available, otherwise instances.
    func handleNotchTap() {
        notchOpen(reason: .click)
    }

    func showChat(for session: SessionState) {
        // Avoid unnecessary updates if already showing this chat
        if case .chat(let current) = contentType, current.sessionId == session.sessionId {
            return
        }
        contentType = .chat(session)
    }

    /// Go back to instances list and clear saved chat state
    func exitChat() {
        keyboardActivateTrigger = nil
        keyboardReplyTrigger = nil
        currentChatSession = nil
        contentType = .instances
    }

    /// Push a sub-page onto the navigation stack.
    /// If the stack is empty, records the current content type as the base for back navigation.
    func pushTo(_ contentType: NotchContentType) {
        // Reset transient agents-page state BEFORE the new View is
        // created. Hooking into navigation (rather than the View's
        // `onAppear` / `onChange`) guarantees the picker is closed by
        // the time the new View's GeometryReader measures — otherwise
        // the first measurement would snapshot the still-expanded
        // picker height (base + 88) into `agentsBaseHeight`, and the
        // panel would re-open at the expanded height with the picker
        // closed (empty space at the bottom).
        if self.contentType == .agents {
            agentsClaudeDirPickerExpanded = false
            agentsContentHeight = agentsBaseHeight
        }
        if navigationStack.isEmpty {
            navigationStack.append(self.contentType)
        }
        navigationStack.append(contentType)
        self.contentType = contentType
        settingsFocusedIndex = -1
    }

    /// Navigate back from a sub-page (e.g. shortcuts) to the previous page
    func navigateBack() {
        keyboardActivateTrigger = nil
        // Clear the reply trigger here too: SessionListView re-subscribes to
        // $keyboardReplyTrigger on re-mount, and @Published replays the current
        // value — a stale UUID would immediately bounce back into the question
        // panel (the "⌃H flashed back to question" bug, 2026-09-28).
        keyboardReplyTrigger = nil
        // See `pushTo` — same reset applies when leaving agents via Back.
        if self.contentType == .agents {
            agentsClaudeDirPickerExpanded = false
            agentsContentHeight = agentsBaseHeight
        }
        guard !navigationStack.isEmpty else {
            contentType = .instances
            settingsFocusedIndex = -1
            return
        }
        navigationStack.removeLast()
        contentType = navigationStack.last ?? .instances
        settingsFocusedIndex = -1
    }

    /// Select the previous item (session or settings row)
    func selectPreviousItem() {
        guard status == .opened else { return }
        switch contentType {
        case .instances:
            guard instancesPageSessionCount > 0 else { return }
            // If nothing selected (-1), select the last item
            if keyboardSelectedIndex == -1 {
                keyboardSelectedIndex = instancesPageSessionCount - 1
            } else {
                keyboardSelectedIndex = max(0, keyboardSelectedIndex - 1)
            }
        case .menu:
            // If nothing selected (-1), select the last item
            if settingsFocusedIndex == -1 {
                settingsFocusedIndex = menuItemCount - 1
            } else {
                settingsFocusedIndex = max(0, settingsFocusedIndex - 1)
            }
        case .shortcuts:
            // If nothing selected (-1), select the last item
            if settingsFocusedIndex == -1 {
                settingsFocusedIndex = shortcutsItemCount - 1
            } else {
                settingsFocusedIndex = max(0, settingsFocusedIndex - 1)
            }
        case .agents:
            if settingsFocusedIndex == -1 {
                settingsFocusedIndex = agentsItemCount - 1
            } else {
                settingsFocusedIndex = max(0, settingsFocusedIndex - 1)
            }
        case .performance:
            if settingsFocusedIndex == -1 {
                settingsFocusedIndex = performanceItemCount - 1
            } else {
                settingsFocusedIndex = max(0, settingsFocusedIndex - 1)
            }
        case .performanceSettings:
            if settingsFocusedIndex == -1 {
                settingsFocusedIndex = performanceSettingsItemCount - 1
            } else {
                settingsFocusedIndex = max(0, settingsFocusedIndex - 1)
            }
        case .betaFeatures:
            if settingsFocusedIndex == -1 {
                settingsFocusedIndex = BetaFeaturesSettingsLayout.itemCount - 1
            } else {
                settingsFocusedIndex = max(0, settingsFocusedIndex - 1)
            }
        case .chat:
            // Chat scroll is handled by hardcoded keys in `ShortcutManager`
            // (↑/↓/⌃F/⌃B/⌃G), independent of the settings-page shortcuts.
            // ⌃N/P are "previous/next session" — semantically navigation,
            // not scrolling — so they don't scroll chat here.
            break
        case .question:
            // Question panel drives its own option selection (Task 15+);
            // settings-page keyboard nav does not apply here.
            break
        }
    }

    /// Select the next item (session or settings row)
    func selectNextItem() {
        guard status == .opened else { return }
        switch contentType {
        case .instances:
            guard instancesPageSessionCount > 0 else { return }
            // If nothing selected (-1), select the first item
            if keyboardSelectedIndex == -1 {
                keyboardSelectedIndex = 0
            } else {
                keyboardSelectedIndex = min(instancesPageSessionCount - 1, keyboardSelectedIndex + 1)
            }
        case .menu:
            // If nothing selected (-1), select the first item
            if settingsFocusedIndex == -1 {
                settingsFocusedIndex = 0
            } else {
                settingsFocusedIndex = min(menuItemCount - 1, settingsFocusedIndex + 1)
            }
        case .shortcuts:
            // If nothing selected (-1), select the first item
            if settingsFocusedIndex == -1 {
                settingsFocusedIndex = 0
            } else {
                settingsFocusedIndex = min(shortcutsItemCount - 1, settingsFocusedIndex + 1)
            }
        case .agents:
            if settingsFocusedIndex == -1 {
                settingsFocusedIndex = 0
            } else {
                settingsFocusedIndex = min(agentsItemCount - 1, settingsFocusedIndex + 1)
            }
        case .performance:
            if settingsFocusedIndex == -1 {
                settingsFocusedIndex = 0
            } else {
                settingsFocusedIndex = min(performanceItemCount - 1, settingsFocusedIndex + 1)
            }
        case .performanceSettings:
            if settingsFocusedIndex == -1 {
                settingsFocusedIndex = 0
            } else {
                settingsFocusedIndex = min(performanceSettingsItemCount - 1, settingsFocusedIndex + 1)
            }
        case .betaFeatures:
            if settingsFocusedIndex == -1 {
                settingsFocusedIndex = 0
            } else {
                settingsFocusedIndex = min(
                    BetaFeaturesSettingsLayout.itemCount - 1,
                    settingsFocusedIndex + 1
                )
            }
        case .chat:
            // See `selectPreviousItem` — chat scroll is hardcoded in ShortcutManager.
            break
        case .question:
            // See `selectPreviousItem` — question panel handles its own keys.
            break
        }
    }

    /// Activate the currently keyboard-selected item
    func activateSelectedItem() {
        keyboardActivateTrigger = UUID()
    }

    /// Open the question panel for the resolved target (0/1/2+ rule —
    /// SessionListView listens to this trigger and resolves via
    /// KeyboardTargetResolver; 1 waiting session is entered regardless of highlight).
    func activateReplyToQuestion() {
        keyboardReplyTrigger = UUID()
    }

    /// Total focusable items in the menu page
    let menuItemCount: Int = 14
    /// Total focusable items in the shortcuts page (Back + action rows + Restore)
    var shortcutsItemCount: Int { 1 + ShortcutAction.allCases.count + 1 }
    /// Whether the Claude dir picker inside the Agents page is expanded.
    /// Drives keyboard nav index range (2 picker options are inserted when
    /// expanded, shifting hooks-toggle indices).
    @Published var agentsClaudeDirPickerExpanded: Bool = false
    /// Total focusable items on the Agents page.
    ///
    /// Layout: Back (0), Claude main (1), [Claude picker × 2 if expanded],
    /// [Claude hooks if installed], Codex main, [Codex hooks if installed],
    /// OpenCode main, [OpenCode hooks if installed], Cursor main,
    /// [Cursor hooks if installed], Antigravity main,
    /// [Antigravity hooks if installed], Trae main, [Trae hooks if
    /// installed], WorkBuddy main, [WorkBuddy hooks if installed], MiniMax
    /// main, [MiniMax hooks if installed], Debug log. Order follows the visual
    /// order of the page.
    var agentsItemCount: Int {
        var count = 1 + 1 + 1 + 1 + 1 + 1 + 1 + 1 + 1 + 1 // Back + eight provider mains (Claude/Codex/OpenCode/Cursor/Antigravity/Trae/WorkBuddy/MiniMax) + Debug log
        if agentsClaudeDirPickerExpanded { count += 2 }
        if AgentPathsResolver.isInstalled(.claude)      { count += 1 }
        if AgentPathsResolver.isInstalled(.codex)       { count += 1 }
        if AgentPathsResolver.isInstalled(.opencode)    { count += 1 }
        if AgentPathsResolver.isInstalled(.cursor)      { count += 1 }
        if AgentPathsResolver.isInstalled(.antigravity) { count += 1 }
        if AgentPathsResolver.isInstalled(.trae)        { count += 1 }
        if AgentPathsResolver.isInstalled(.workbuddy)   { count += 1 }
        if AgentPathsResolver.isInstalled(.minimax)     { count += 1 }
        return count
    }
    /// Whether the "Visible Metrics" section is expanded in performance settings.
    @Published var performanceSettingsMetricsExpanded: Bool = false
    /// Total focusable items in the performance settings page.
    /// Back + 2 toggles + 1 header + (4 sub-toggles when expanded).
    var performanceSettingsItemCount: Int {
        performanceSettingsMetricsExpanded ? 8 : 4
    }
    /// Total focusable items in the current performance page.
    var performanceItemCount: Int {
        if case .performance(.overview) = contentType {
            return 1 + AppSettings.performanceVisibleSections.count
        }
        return 1
    }

    /// Route a shortcut action to the appropriate handler
    func handleShortcutAction(_ action: ShortcutAction) {
        switch action {
        case .toggleNotch:
            if status == .opened {
                // If panel is open but window isn't key, bring focus to it
                // (so keyboard shortcuts work). Only close if already focused.
                let notchWindow = NSApp.windows.first { $0 is NotchPanel }
                if NSApp.keyWindow === notchWindow {
                    notchClose(restorePreviousApp: true)
                } else {
                    NSApp.activate(ignoringOtherApps: false)
                    notchWindow?.makeKey()
                }
            } else {
                notchOpen(reason: .click)
            }
        case .closeNotch:
            notchClose(restorePreviousApp: true)
        case .selectPrevious:
            selectPreviousItem()
        case .selectNext:
            selectNextItem()
        case .enterSession:
            activateSelectedItem()
        case .replyToQuestion:
            activateReplyToQuestion()
        case .navigateBack:
            navigateBack()
        case .openSettings:
            if contentType != .menu {
                toggleMenu()
            }
        case .togglePeek:
            NotificationCenter.default.post(name: .togglePeekNotification, object: nil)
        }
    }

    /// Perform boot animation: expand briefly then collapse
    func performBootAnimation() {
        notchOpen(reason: .boot)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self = self, self.openReason == .boot else { return }
            self.notchClose()
        }
    }
}
