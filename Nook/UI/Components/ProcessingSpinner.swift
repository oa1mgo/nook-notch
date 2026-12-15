//
//  ProcessingSpinner.swift
//  Nook
//
//  Animated symbol spinner for processing state
//

import Combine
import SwiftUI

enum SessionLoadingStyle {
    static let symbols = ["·", "✢", "✳", "∗", "✻", "✽"]
    static let frameDuration: TimeInterval = 0.15

    static func tint(for provider: SessionProvider) -> Color {
        switch provider {
        case .claude:
            return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex:
            return Color(red: 0.35, green: 0.62, blue: 0.96)
        case .opencode:
            // OpenCode's mark is monochrome, so keep it neutral. This also
            // reserves green for Trae's brand color (#32F08C).
            return Color(red: 0.93, green: 0.95, blue: 0.97)
        case .cursor:
            return Color(red: 0.70, green: 0.70, blue: 0.68)
        case .antigravity:
            return Color(red: 0.62, green: 0.48, blue: 0.98)
        case .trae:
            // Official Trae brand green (#32F08C).
            return Color(red: 0.196, green: 0.941, blue: 0.549)
        case .workbuddy:
            // WorkBuddy brand teal (#0FB99B) — deliberately distinct from
            // Trae's green so the two desktop agents don't read as one.
            return Color(red: 0.059, green: 0.725, blue: 0.608)
        case .minimax:
            // MiniMax Code brand blue (#00B0FF) from the octopus mark.
            return Color(red: 0.0, green: 0.69, blue: 1.0)
        }
    }
}

struct ProcessingSpinner: View {
    let color: Color
    @State private var phase: Int = 0

    private let timer = Timer.publish(
        every: SessionLoadingStyle.frameDuration,
        on: .main,
        in: .common
    ).autoconnect()

    init(color: Color = SessionLoadingStyle.tint(for: .claude)) {
        self.color = color
    }

    init(provider: SessionProvider) {
        self.color = SessionLoadingStyle.tint(for: provider)
    }

    var body: some View {
        Text(SessionLoadingStyle.symbols[phase % SessionLoadingStyle.symbols.count])
            .font(.system(size: 16, weight: .bold))
            .foregroundColor(color)
            .frame(width: 16, alignment: .center)
            .onReceive(timer) { _ in
                phase = (phase + 1) % SessionLoadingStyle.symbols.count
            }
    }
}

struct SessionLoadingRow: View {
    let provider: SessionProvider
    var turnId: String = ""

    @State private var dotCount: Int = 1

    private let timer = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()
    private let baseTexts = ["Processing", "Working"]

    private var tint: Color {
        SessionLoadingStyle.tint(for: provider)
    }

    private var baseText: String {
        let index = abs(turnId.hashValue) % baseTexts.count
        return baseTexts[index]
    }

    private var dots: String {
        String(repeating: ".", count: dotCount)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            // Keep the 6pt icon column so the spinner center lines up with
            // tool-row status dots; the trailing padding supplies the text
            // gap that the old 16pt-wide frame used to provide.
            ProcessingSpinner(provider: provider)
                .frame(width: 6, height: 16)
                .padding(.trailing, 4)

            Text(baseText + dots)
                .font(.system(size: 13))
                .foregroundColor(tint)

            Spacer()
        }
        .onReceive(timer) { _ in
            dotCount = (dotCount % 3) + 1
        }
    }
}

#Preview {
    ProcessingSpinner()
        .frame(width: 30, height: 30)
        .background(.black)
}
