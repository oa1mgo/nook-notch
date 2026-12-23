//
//  NotchActivityCoordinator.swift
//  Nook
//
//  Coordinates live activities and expanding views for the notch
//

import Combine
import SwiftUI

// MARK: - Activity Types

/// Types of activities that can be shown in the notch
enum NotchActivityType: Equatable {
    case claude      // Claude is processing
    case codex       // Codex is processing
    case opencode    // OpenCode is processing
    case cursor      // Cursor is processing
    case antigravity // Antigravity is processing
    case trae        // Trae is processing
    case workbuddy   // WorkBuddy is processing
    case minimax     // MiniMax Code is processing
    case none
}

// MARK: - Expanding Activity

/// An activity that expands the notch to the sides
struct ExpandingActivity: Equatable {
    var show: Bool = false
    var type: NotchActivityType = .none
    var value: CGFloat = 0

    static let empty = ExpandingActivity()
}

// MARK: - Peek Notification

/// Types of peek notifications
enum PeekNotificationType: Equatable {
    case agentStatus    // Show AI agent status
    case musicStatus    // Show music status
}

/// A temporary notification shown at the bottom of the notch
struct PeekNotification: Equatable {
    var show: Bool = false
    var type: PeekNotificationType = .agentStatus
    var message: String = ""
    var icon: String = "checkmark.circle.fill"
    var persistent: Bool = false
    /// How long the peek stays visible before auto-hiding.
    var duration: TimeInterval = 3.0
    /// Provider whose logo should be shown instead of `icon`.
    var provider: SessionProvider?

    static let empty = PeekNotification()
}

// MARK: - Coordinator

/// Coordinates notch activities and state
@MainActor
class NotchActivityCoordinator: ObservableObject {
    static let shared = NotchActivityCoordinator()

    // MARK: - Published State

    /// Current expanding activity (expands notch to sides)
    @Published var expandingActivity: ExpandingActivity = .empty {
        didSet {
            if expandingActivity.show {
                scheduleActivityHide()
            } else {
                activityTask?.cancel()
            }
        }
    }

    /// Peek notification shown at the bottom of the notch (e.g., agent completion, music peek)
    @Published var peekNotification: PeekNotification = .empty {
        didSet {
            // In-place text refreshes must keep the original hide deadline:
            // a live peek whose label changes should not restart its timer.
            if suppressesPeekHideReschedule { return }
            if peekNotification.show {
                schedulePeekHide()
            } else {
                peekTask?.cancel()
            }
        }
    }

    /// Set while `updateLiveAgentPeek` mutates the notification in place.
    private var suppressesPeekHideReschedule = false

    /// Duration before auto-hiding the activity
    var activityDuration: TimeInterval = 0 // 0 = manual control (won't auto-hide)

    // MARK: - Private

    private var activityTask: Task<Void, Never>?
    private var peekTask: Task<Void, Never>?

    private init() {}

    // MARK: - Expanding Activity API

    /// Show an expanding activity
    func showActivity(
        type: NotchActivityType,
        value: CGFloat = 0,
        duration: TimeInterval = 0
    ) {
        activityDuration = duration

        withAnimation(.smooth) {
            expandingActivity = ExpandingActivity(
                show: true,
                type: type,
                value: value
            )
        }
    }

    /// Hide the current activity
    func hideActivity() {
        withAnimation(.smooth) {
            expandingActivity = .empty
        }
    }

    /// Toggle activity visibility
    func toggleActivity(type: NotchActivityType, value: CGFloat = 0) {
        if expandingActivity.show && expandingActivity.type == type {
            hideActivity()
        } else {
            showActivity(type: type, value: value)
        }
    }

    // MARK: - Peek Notification API

    /// Show a peek notification
    func showPeek(
        type: PeekNotificationType,
        message: String = "",
        icon: String = "checkmark.circle.fill",
        duration: TimeInterval = 3.0,
        persistent: Bool = false,
        provider: SessionProvider? = nil
    ) {
        withAnimation(.smooth) {
            peekNotification = PeekNotification(
                show: true,
                type: type,
                message: message,
                icon: icon,
                persistent: persistent,
                duration: duration,
                provider: provider
            )
        }
    }

    /// Show agent status peek notification (e.g., agent running)
    func showAgentStatusPeek(
        message: String = "Agent",
        duration: TimeInterval = 3.0,
        provider: SessionProvider? = nil
    ) {
        showPeek(
            type: .agentStatus,
            message: message,
            icon: "cpu",
            duration: duration,
            provider: provider
        )
    }

    /// In-place refresh for the live agent peek: update the text and provider
    /// without replaying the appearance animation. The auto-hide timer keeps
    /// its original deadline instead of restarting on every refresh.
    func updateLiveAgentPeek(message: String, provider: SessionProvider?) {
        guard peekNotification.show, peekNotification.type == .agentStatus else { return }
        suppressesPeekHideReschedule = true
        peekNotification.message = message
        peekNotification.provider = provider
        suppressesPeekHideReschedule = false
    }

    /// Show music status peek notification
    func showMusicStatusPeek(message: String = "", duration: TimeInterval = 2.0) {
        let displayMessage = message.isEmpty ? "Music" : message
        showPeek(type: .musicStatus, message: displayMessage, icon: "music.note", duration: duration)
    }

    /// Hide the peek notification
    func hidePeek() {
        withAnimation(.smooth) {
            peekNotification = .empty
        }
    }

    // MARK: - Private

    private func scheduleActivityHide() {
        activityTask?.cancel()

        // Duration of 0 means manual control - don't auto-hide
        guard activityDuration > 0 else { return }

        let currentType = expandingActivity.type
        activityTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.activityDuration ?? 3))
            guard let self = self, !Task.isCancelled else { return }

            // Only hide if still showing the same type
            if self.expandingActivity.type == currentType {
                self.hideActivity()
            }
        }
    }

    private func schedulePeekHide() {
        peekTask?.cancel()

        // Persistent notifications don't auto-hide
        if peekNotification.persistent { return }

        let currentType = peekNotification.type
        let duration = peekNotification.duration
        peekTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self = self, !Task.isCancelled else { return }

            // Only hide if still showing the same type
            if self.peekNotification.type == currentType && self.peekNotification.show {
                self.hidePeek()
            }
        }
    }
}
