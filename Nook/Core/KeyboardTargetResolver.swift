//  KeyboardTargetResolver.swift
//  Nook
//
//  Keyboard target resolution shared by permission Y/N/A and question ⌃R
//  (mirrors permission-shortcuts spec §2:
//  docs/superpowers/specs/2026-09-23-session-list-permission-shortcuts-design.md).
//  Spec: docs/specs/2026-09-29-session-list-reply-shortcut-target-design.md

import Foundation

enum KeyboardTargetResolver {
    /// 0 → none; 1 → the single target regardless of highlight; 2+ → the
    /// highlighted session must itself be a target, else none.
    /// `highlighted` is nil when there is no valid highlight
    /// (`keyboardSelectedIndex == -1` or out of range).
    /// Match by sessionId — SessionState's synthesized Equatable deep-compares
    /// chatItems/toolTracker etc., and "same session" is an id question.
    static func resolve(from targets: [SessionState], highlighted: SessionState?) -> SessionState? {
        switch targets.count {
        case 0: return nil
        case 1: return targets[0]
        default:
            guard let highlighted,
                  targets.contains(where: { $0.sessionId == highlighted.sessionId })
            else { return nil }
            return highlighted
        }
    }
}

/// Shared row ordering for the instances list.
///
/// `KeyboardTargetResolver` maps `keyboardSelectedIndex` to a row, so keyboard
/// handling outside `SessionListView` must sort with the exact same rule.
enum SessionListOrdering {
    /// Priority: active (approval/processing/compacting) > waitingForInput > idle
    /// Secondary sort: by last user message date (stable - doesn't change when
    /// agent responds). Approval requests share priority with processing to
    /// avoid layout shift.
    static func sorted(_ instances: [SessionState]) -> [SessionState] {
        instances.sorted { a, b in
            let priorityA = priority(a.phase)
            let priorityB = priority(b.phase)
            if priorityA != priorityB {
                return priorityA < priorityB
            }
            let dateA = a.lastUserMessageDate ?? a.lastActivity
            let dateB = b.lastUserMessageDate ?? b.lastActivity
            return dateA > dateB
        }
    }

    /// Lower number = higher priority
    static func priority(_ phase: SessionPhase) -> Int {
        switch phase {
        case .waitingForApproval, .waitingForTerminalApproval, .processing, .compacting: return 0
        case .waitingForInput: return 1
        case .idle, .ended: return 2
        case .disconnected: return 2
        }
    }
}
