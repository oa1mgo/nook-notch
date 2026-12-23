//
//  AgentProviderIcons.swift
//  Nook
//
//  Provider-specific activity and logo icons.
//

import Combine
import SwiftUI

struct AgentIcon: View {
    let provider: SessionProvider
    var size: CGFloat = 14
    var color: Color = .white
    var animate: Bool = false

    var body: some View {
        switch provider {
        case .claude:
            ClaudeCrabIcon(size: size, color: color, animateLegs: animate)
        case .codex:
            ChatGPTLogoIcon(size: size, color: color, isAnimating: animate)
        case .opencode:
            // Use the brand ring (not the generic `terminal` SF
            // Symbol) so all four providers are visually
            // distinguishable in the activity row. The ring
            // opacity-pulses when `animate` is true.
            OpenCodeLogoIcon(size: size, color: color, isAnimating: animate)
        case .cursor:
            CursorLogoIcon(size: size, color: color, isAnimating: animate)
        case .antigravity:
            AntigravityLogoIcon(size: size, color: color, isAnimating: animate)
        case .trae:
            TraeLogoIcon(size: size, color: color, isAnimating: animate)
        case .workbuddy:
            WorkBuddyLogoIcon(size: size, color: color, isAnimating: animate)
        case .minimax:
            MiniMaxLogoIcon(size: size, color: color, isAnimating: animate)
        }
    }
}

/// Trae brand mark from lobehub/lobe-icons ("TRAE", 24×24 viewBox,
/// evenodd fill): a square frame with a stepped bottom-left corner and
/// two diamond cut-outs. Source: https://lobehub.com/zh/icons/trae
struct TraeLogoIcon: View {
    let size: CGFloat
    let color: Color
    var isAnimating: Bool = false

    @State private var pulse: Bool = false

    init(size: CGFloat = 16, color: Color = .white, isAnimating: Bool = false) {
        self.size = size
        self.color = color
        self.isAnimating = isAnimating
    }

    var body: some View {
        Canvas { context, canvasSize in
            let edge = min(canvasSize.width, canvasSize.height)
            let scale = edge / 24
            let xOffset = (canvasSize.width - edge) / 2
            let yOffset = (canvasSize.height - edge) / 2

            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: xOffset + x * scale, y: yOffset + y * scale)
            }

            // Outer frame plus the rectangular hole, filled even-odd so
            // the interior stays transparent (the notch background shows
            // through, matching the official monochrome mark).
            var frame = Path()
            frame.move(to: point(24, 20.541))
            frame.addLine(to: point(3.428, 20.541))
            frame.addLine(to: point(3.428, 17.115))
            frame.addLine(to: point(0, 17.115))
            frame.addLine(to: point(0, 3.4))
            frame.addLine(to: point(24, 3.4))
            frame.closeSubpath()

            frame.move(to: point(3.428, 17.115))
            frame.addLine(to: point(20.572, 17.115))
            frame.addLine(to: point(20.572, 6.827))
            frame.addLine(to: point(3.428, 6.827))
            frame.closeSubpath()

            context.fill(frame, with: .color(color), style: FillStyle(eoFill: true))

            // Two diamond "eyes" inside the cut-out.
            func diamond(centerX: CGFloat, centerY: CGFloat, halfDiagonal: CGFloat) -> Path {
                var path = Path()
                path.move(to: point(centerX + halfDiagonal, centerY))
                path.addLine(to: point(centerX, centerY + halfDiagonal))
                path.addLine(to: point(centerX - halfDiagonal, centerY))
                path.addLine(to: point(centerX, centerY - halfDiagonal))
                path.closeSubpath()
                return path
            }

            var diamonds = Path()
            diamonds.addPath(diamond(centerX: 9.5765, centerY: 11.919, halfDiagonal: 2.4245))
            diamonds.addPath(diamond(centerX: 16.4335, centerY: 11.918, halfDiagonal: 2.424))
            context.fill(diamonds, with: .color(color))
        }
        .frame(width: size, height: size)
        .opacity(isAnimating ? (pulse ? 1.0 : 0.75) : 1.0)
        .onAppear {
            guard isAnimating else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .onChange(of: isAnimating) { _, newValue in
            if newValue {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            } else {
                pulse = false
            }
        }
    }
}

/// WorkBuddy (Tencent CodeBuddy desktop) brand mark from lobehub/lobe-icons
/// (24×24 viewBox, evenodd fill): a stylized chat-bubble body plus two
/// capsule "eyes". Source: https://lobehub.com/zh/icons/workbuddy
struct WorkBuddyLogoIcon: View {
    let size: CGFloat
    let color: Color
    var isAnimating: Bool = false

    @State private var pulse: Bool = false

    init(size: CGFloat = 16, color: Color = .white, isAnimating: Bool = false) {
        self.size = size
        self.color = color
        self.isAnimating = isAnimating
    }

    var body: some View {
        Canvas { context, canvasSize in
            let edge = min(canvasSize.width, canvasSize.height)
            let scale = edge / 24
            let xOffset = (canvasSize.width - edge) / 2
            let yOffset = (canvasSize.height - edge) / 2

            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: xOffset + x * scale, y: yOffset + y * scale)
            }

            var p = Path()

            // Main outline.
            p.move(to: pt(18.777, 1.647))
            p.addCurve(to: pt(19.749, 2.157), control1: pt(19.057, 1.627), control2: pt(19.313, 1.761))
            p.addCurve(to: pt(23.067, 6.609), control1: pt(20.767, 3.083), control2: pt(22.186, 4.985))
            p.addLine(to: pt(23.407, 7.240))
            p.addLine(to: pt(23.889, 7.480))
            p.addLine(to: pt(23.999, 7.540))
            p.addLine(to: pt(23.999, 11.178))
            p.addCurve(to: pt(18.679, 9.948), control1: pt(22.600, 9.796), control2: pt(20.542, 9.321))
            p.addCurve(to: pt(16.599, 11.030), control1: pt(18.188, 10.114), control2: pt(17.658, 10.419))
            p.addLine(to: pt(10.509, 14.546))
            p.addCurve(to: pt(8.534, 15.805), control1: pt(9.452, 15.156), control2: pt(8.923, 15.462))
            p.addCurve(to: pt(7.041, 21.377), control1: pt(6.959, 17.192), control2: pt(6.371, 19.388))
            p.addCurve(to: pt(8.123, 23.457), control1: pt(7.206, 21.867), control2: pt(7.512, 22.397))
            p.addLine(to: pt(8.438, 24.000))
            p.addLine(to: pt(5.178, 24.000))
            p.addCurve(to: pt(3.239, 23.623), control1: pt(4.493, 24.000), control2: pt(3.838, 23.865))
            p.addCurve(to: pt(3.708, 21.288), control1: pt(3.070, 22.667), control2: pt(3.230, 21.834))
            p.addCurve(to: pt(3.838, 20.795), control1: pt(3.866, 21.108), control2: pt(3.872, 21.099))
            p.addCurve(to: pt(3.781, 19.084), control1: pt(3.778, 20.227), control2: pt(3.759, 19.655))
            p.addLine(to: pt(3.801, 18.640))
            p.addLine(to: pt(3.134, 17.460))
            p.addCurve(to: pt(1.192, 12.900), control1: pt(2.100, 15.622), control2: pt(1.445, 14.078))
            p.addCurve(to: pt(1.232, 11.754), control1: pt(1.059, 12.253), control2: pt(1.067, 11.966))
            p.addCurve(to: pt(2.054, 11.420), control1: pt(1.332, 11.626), control2: pt(1.659, 11.493))
            p.addCurve(to: pt(7.629, 11.830), control1: pt(3.048, 11.245), control2: pt(5.216, 11.403))
            p.addLine(to: pt(7.879, 11.873))
            p.addLine(to: pt(8.430, 11.386))
            p.addCurve(to: pt(11.071, 9.424), control1: pt(9.345, 10.576), control2: pt(9.952, 10.122))
            p.addCurve(to: pt(15.038, 7.617), control1: pt(12.238, 8.694), control2: pt(13.555, 8.093))
            p.addLine(to: pt(15.514, 7.465))
            p.addLine(to: pt(15.775, 6.777))
            p.addCurve(to: pt(18.355, 1.877), control1: pt(16.712, 4.306), control2: pt(17.671, 2.484))
            p.closeSubpath()

            // Two capsule "eyes".
            p.move(to: pt(12.139, 18.200))
            p.addCurve(to: pt(13.781, 18.640), control1: pt(12.714, 17.869), control2: pt(13.449, 18.066))
            p.addLine(to: pt(15.077, 20.883))
            p.addCurve(to: pt(14.610, 22.479), control1: pt(15.373, 21.454), control2: pt(15.167, 22.157))
            p.addCurve(to: pt(12.994, 22.086), control1: pt(14.053, 22.801), control2: pt(13.341, 22.628))
            p.addLine(to: pt(11.698, 19.843))
            p.addCurve(to: pt(11.577, 18.930), control1: pt(11.538, 19.567), control2: pt(11.495, 19.238))
            p.addCurve(to: pt(12.138, 18.199), control1: pt(11.660, 18.621), control2: pt(11.862, 18.359))
            p.closeSubpath()

            p.move(to: pt(18.629, 14.452))
            p.addCurve(to: pt(20.271, 14.892), control1: pt(19.204, 14.121), control2: pt(19.939, 14.318))
            p.addLine(to: pt(21.566, 17.136))
            p.addCurve(to: pt(21.584, 18.354), control1: pt(21.792, 17.509), control2: pt(21.799, 17.975))
            p.addCurve(to: pt(20.529, 18.963), control1: pt(21.369, 18.733), control2: pt(20.965, 18.966))
            p.addCurve(to: pt(19.483, 18.339), control1: pt(20.093, 18.960), control2: pt(19.693, 18.721))
            p.addLine(to: pt(18.188, 16.096))
            p.addCurve(to: pt(18.067, 15.183), control1: pt(18.028, 15.820), control2: pt(17.985, 15.491))
            p.addCurve(to: pt(18.628, 14.452), control1: pt(18.150, 14.874), control2: pt(18.352, 14.612))
            p.closeSubpath()

            context.fill(p, with: .color(color), style: FillStyle(eoFill: true))
        }
        .frame(width: size, height: size)
        .opacity(isAnimating ? (pulse ? 1.0 : 0.75) : 1.0)
        .onAppear {
            guard isAnimating else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .onChange(of: isAnimating) { _, newValue in
            if newValue {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            } else {
                pulse = false
            }
        }
    }
}

/// Compact ChatGPT mark used only for live Codex activity in the notch.
/// The Agents settings page keeps `CodexLogoIcon`, where the Codex product
/// identity is still the more useful label.
struct ChatGPTLogoIcon: View {
    let size: CGFloat
    let color: Color
    var isAnimating: Bool = false

    init(size: CGFloat = 16, color: Color = .white, isAnimating: Bool = false) {
        self.size = size
        self.color = color
        self.isAnimating = isAnimating
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let cycle = timeline.date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: 1.7) / 1.7
            let triangle = cycle < 0.5 ? cycle * 2 : (1 - cycle) * 2
            let easedPulse = triangle * triangle * (3 - 2 * triangle)

            Image("ChatGPTLogo")
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .foregroundStyle(color)
                .frame(width: size, height: size)
                .scaleEffect(isAnimating ? CGFloat(0.88 + 0.12 * easedPulse) : 1.0)
                .opacity(isAnimating ? 0.72 + 0.28 * easedPulse : 1.0)
        }
    }
}

/// MiniMax Code product mark: the blue octopus the current app ships with
/// (not the flat `minimax` glyph on lobehub). Rendered as a template so it
/// inherits the provider tint like the other monochrome marks.
struct MiniMaxLogoIcon: View {
    let size: CGFloat
    let color: Color
    var isAnimating: Bool = false

    @State private var pulse: Bool = false

    init(size: CGFloat = 16, color: Color = .white, isAnimating: Bool = false) {
        self.size = size
        self.color = color
        self.isAnimating = isAnimating
    }

    var body: some View {
        Image("MiniMaxCodeLogo")
            .resizable()
            .renderingMode(.template)
            .interpolation(.high)
            .scaledToFit()
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .opacity(isAnimating ? (pulse ? 1.0 : 0.45) : 1.0)
            .onAppear {
                guard isAnimating else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
            .onChange(of: isAnimating) { _, value in
                if value {
                    withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                        pulse = true
                    }
                } else {
                    pulse = false
                }
            }
    }
}

struct CursorLogoIcon: View {
    let size: CGFloat
    let color: Color
    var isAnimating: Bool = false

    @State private var pulse: Bool = false

    init(size: CGFloat = 16, color: Color = Color(red: 0.70, green: 0.70, blue: 0.68), isAnimating: Bool = false) {
        self.size = size
        self.color = color
        self.isAnimating = isAnimating
    }

    var body: some View {
        Canvas { context, canvasSize in
            let edge = min(canvasSize.width, canvasSize.height)
            let scale = edge / 100
            let xOffset = (canvasSize.width - edge) / 2
            let yOffset = (canvasSize.height - edge) / 2

            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: xOffset + x * scale, y: yOffset + y * scale)
            }

            func polygon(_ points: [CGPoint]) -> Path {
                var path = Path()
                guard let first = points.first else { return path }
                path.move(to: first)
                for point in points.dropFirst() {
                    path.addLine(to: point)
                }
                path.closeSubpath()
                return path
            }

            let top = point(50, 3)
            let upperRight = point(94, 27)
            let lowerRight = point(94, 72)
            let bottom = point(50, 97)
            let lowerLeft = point(6, 72)
            let upperLeft = point(6, 27)
            let center = point(50, 52)

            context.fill(
                polygon([top, upperRight, lowerRight, bottom, lowerLeft, upperLeft]),
                with: .color(Color.black.opacity(0.50))
            )
            context.fill(
                polygon([upperLeft, center, bottom, lowerLeft]),
                with: .color(color.opacity(0.58))
            )
            context.fill(
                polygon([center, lowerRight, bottom]),
                with: .color(color.opacity(0.42))
            )
            // Brightest "top" face — this is the highlight the user
            // notices. Pulse its opacity to signal "processing".
            let topHighlight = isAnimating ? (pulse ? 0.95 : 0.45) : 0.92
            context.fill(
                polygon([upperLeft, upperRight, center]),
                with: .color(Color.white.opacity(topHighlight))
            )
            context.fill(
                polygon([upperRight, point(63, 91), center]),
                with: .color(Color.white.opacity(0.72))
            )
        }
        .frame(width: size, height: size)
        .onAppear {
            guard isAnimating else { return }
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .onChange(of: isAnimating) { _, newValue in
            if newValue {
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            } else {
                pulse = false
            }
        }
    }
}

struct ClaudeCrabIcon: View {
    let size: CGFloat
    let color: Color
    var animateLegs: Bool = false

    @State private var legPhase: Int = 0

    private let legTimer = Timer.publish(every: 0.15, on: .main, in: .common).autoconnect()

    init(size: CGFloat = 16, color: Color = Color(red: 0.85, green: 0.47, blue: 0.34), animateLegs: Bool = false) {
        self.size = size
        self.color = color
        self.animateLegs = animateLegs
    }

    var body: some View {
        Canvas { context, canvasSize in
            // Crab content is natively 66×52 (landscape). The icon's
            // frame is square (size × size) so the carousel peek width
            // matches the other square providers — the crab content is
            // scaled to fit the frame's WIDTH (scale = size/66) and
            // centered vertically. This keeps the crab's aspect ratio
            // (no horizontal stretching) and the empty top/bottom
            // sliver lets the notch background show through.
            let scale = size / 66.0
            let scaledContentHeight = 52 * scale
            let xOffset = (canvasSize.width - 66 * scale) / 2
            let yOffset = (canvasSize.height - scaledContentHeight) / 2

            let leftAntenna = Path { path in
                path.addRect(CGRect(x: 0, y: 13, width: 6, height: 13))
            }.applying(CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: xOffset / scale, y: yOffset / scale))
            context.fill(leftAntenna, with: .color(color))

            let rightAntenna = Path { path in
                path.addRect(CGRect(x: 60, y: 13, width: 6, height: 13))
            }.applying(CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: xOffset / scale, y: yOffset / scale))
            context.fill(rightAntenna, with: .color(color))

            let baseLegPositions: [CGFloat] = [6, 18, 42, 54]
            let baseLegHeight: CGFloat = 13
            let legHeightOffsets: [[CGFloat]] = [
                [3, -3, 3, -3],
                [0, 0, 0, 0],
                [-3, 3, -3, 3],
                [0, 0, 0, 0],
            ]
            let currentHeightOffsets = animateLegs ? legHeightOffsets[legPhase % 4] : [CGFloat](repeating: 0, count: 4)

            for (index, xPos) in baseLegPositions.enumerated() {
                let heightOffset = currentHeightOffsets[index]
                let legHeight = baseLegHeight + heightOffset
                let leg = Path { path in
                    path.addRect(CGRect(x: xPos, y: 39, width: 6, height: legHeight))
                }.applying(CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: xOffset / scale, y: yOffset / scale))
                context.fill(leg, with: .color(color))
            }

            let body = Path { path in
                path.addRect(CGRect(x: 6, y: 0, width: 54, height: 39))
            }.applying(CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: xOffset / scale, y: yOffset / scale))
            context.fill(body, with: .color(color))

            let leftEye = Path { path in
                path.addRect(CGRect(x: 12, y: 13, width: 6, height: 6.5))
            }.applying(CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: xOffset / scale, y: yOffset / scale))
            context.fill(leftEye, with: .color(.black))

            let rightEye = Path { path in
                path.addRect(CGRect(x: 48, y: 13, width: 6, height: 6.5))
            }.applying(CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: xOffset / scale, y: yOffset / scale))
            context.fill(rightEye, with: .color(.black))
        }
        .frame(width: size, height: size)
        .onReceive(legTimer) { _ in
            if animateLegs {
                legPhase = (legPhase + 1) % 4
            }
        }
    }
}

struct CodexLogoIcon: View {
    let size: CGFloat
    let color: Color
    var isAnimating: Bool = false

    @State private var pulse = false

    init(size: CGFloat = 16, color: Color = Color(red: 0.34, green: 0.64, blue: 0.98), isAnimating: Bool = false) {
        self.size = size
        self.color = color
        self.isAnimating = isAnimating
    }

    var body: some View {
        Canvas { context, canvasSize in
            let edge = min(canvasSize.width, canvasSize.height)
            let scale = edge / 100
            let xOffset = (canvasSize.width - edge) / 2
            let yOffset = (canvasSize.height - edge) / 2

            func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
                CGRect(
                    x: xOffset + x * scale,
                    y: yOffset + y * scale,
                    width: width * scale,
                    height: height * scale
                )
            }

            func roundedRect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, radius: CGFloat) -> Path {
                Path(roundedRect: rect(x, y, width, height), cornerRadius: radius * scale)
            }

            let glowOpacity = isAnimating && pulse ? 0.38 : 0.24
            context.addFilter(.shadow(color: color.opacity(glowOpacity), radius: 7 * scale, x: 0, y: 0))

            let top = Path(ellipseIn: rect(18, 6, 46, 40))
            let right = Path(ellipseIn: rect(48, 16, 39, 42))
            let left = Path(ellipseIn: rect(8, 30, 38, 42))
            let bottom = Path(ellipseIn: rect(23, 48, 52, 38))
            let body = roundedRect(18, 31, 64, 48, radius: 18)
            let fill = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [
                    color.opacity(0.88),
                    Color(red: 0.31, green: 0.35, blue: 1.0),
                    color.opacity(0.96),
                ]),
                startPoint: CGPoint(x: xOffset + 18 * scale, y: yOffset + 8 * scale),
                endPoint: CGPoint(x: xOffset + 72 * scale, y: yOffset + 88 * scale)
            )

            for shape in [top, right, left, bottom, body] {
                context.fill(shape, with: fill)
            }

            context.stroke(Path(ellipseIn: rect(19, 7, 44, 38)), with: .color(.white.opacity(0.22)), lineWidth: 1.6 * scale)

            let promptStroke = StrokeStyle(lineWidth: 10 * scale, lineCap: .round, lineJoin: .round)
            var chevron = Path()
            chevron.move(to: CGPoint(x: xOffset + 34 * scale, y: yOffset + 34 * scale))
            chevron.addLine(to: CGPoint(x: xOffset + 46 * scale, y: yOffset + 50 * scale))
            chevron.addLine(to: CGPoint(x: xOffset + 34 * scale, y: yOffset + 66 * scale))
            context.stroke(chevron, with: .color(.white.opacity(0.92)), style: promptStroke)

            var cursor = Path()
            cursor.move(to: CGPoint(x: xOffset + 57 * scale, y: yOffset + 66 * scale))
            cursor.addLine(to: CGPoint(x: xOffset + 75 * scale, y: yOffset + 66 * scale))
            context.stroke(cursor, with: .color(.white.opacity(0.92)), style: promptStroke)
        }
        .frame(width: size, height: size)
        .onAppear {
            guard isAnimating else { return }
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .onChange(of: isAnimating) { _, newValue in
            if newValue {
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            } else {
                pulse = false
            }
        }
    }
}

/// OpenCode brand mark: a square ring (16×20 outer minus 8×12 inner
/// hole, drawn with even-odd fill). Sourced directly from the
/// project's official SVG asset; the 24×24 viewBox is preserved but
/// the icon is fit-to-box scaled so it sits in a `size` × `size`
/// frame without overflowing.
///
/// Pass `isAnimating: true` to drive the "squat" animation — the
/// ring squashes vertically and bulges horizontally, then springs
/// back, like a ball being pressed down. Volume is roughly preserved
/// (height × 0.7, width × 1.35). The horizontal/vertical
/// cross-sections of the ring also change shape: vertical thickness
/// shrinks to ~1.0pt at peak compression while horizontal
/// thickness grows to ~3.6pt, giving the squish a "leaning" feel.
///
/// Implementation: SwiftUI's `scaleEffect(x:y:anchor:)` modifier
/// rather than transforming inside the Canvas. The modifier-driven
/// approach is more reliable than `GraphicsContext.scaleBy` for
/// driving redraws on `@State` change, and the resulting animation
/// is observable in the SwiftUI view tree (transitions, hit-testing,
/// etc. all stay correct).
struct OpenCodeLogoIcon: View {
    let size: CGFloat
    let color: Color
    var isAnimating: Bool = false

    @State private var squishPhase: CGFloat = 0

    init(size: CGFloat = 16, color: Color = .white, isAnimating: Bool = false) {
        self.size = size
        self.color = color
        self.isAnimating = isAnimating
    }

    /// Scale at peak (phase=1). 0.12 = 12% shrink.
    private let scalePeak: CGFloat = 0.12

    private var animScale: CGFloat {
        isAnimating ? (1.0 - scalePeak * squishPhase) : 1.0
    }

    var body: some View {
        Canvas { context, canvasSize in
            // Source SVG coordinates (24×24 viewBox):
            //   outer: (4, 2) → (20, 22)   = 16 × 20
            //   inner: (8, 6) → (16, 18)   =  8 × 12 (the hole)
            // Translate to origin: outer (0,0)→(16,20), inner (4,4)→(12,16).
            //
            // Fit-to-box: keep the 16:20 aspect ratio; the shorter
            // dimension dictates the scale. For a 16×16 frame that
            // means scale = 16/20 = 0.8 → final icon 12.8×16, ring
            // thickness 4×0.8 = 3.2 units.
            let pathW: CGFloat = 16
            let pathH: CGFloat = 20
            let scale = min(canvasSize.width / pathW, canvasSize.height / pathH)
            let drawW = pathW * scale
            let drawH = pathH * scale
            let xOffset = (canvasSize.width - drawW) / 2
            let yOffset = (canvasSize.height - drawH) / 2

            let outer = CGRect(x: xOffset, y: yOffset, width: drawW, height: drawH)
            let inner = CGRect(
                x: xOffset + 4 * scale,
                y: yOffset + 4 * scale,
                width: 8 * scale,
                height: 12 * scale
            )

            var path = Path()
            path.addRect(outer)
            path.addRect(inner)
            context.fill(
                path,
                with: .color(color),
                style: FillStyle(eoFill: true)
            )
        }
        .frame(width: size, height: size)
        .scaleEffect(animScale, anchor: .center)
        .onAppear {
            guard isAnimating else { return }
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                squishPhase = 1
            }
        }
        .onChange(of: isAnimating) { _, newValue in
            if newValue {
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    squishPhase = 1
                }
            } else {
                withAnimation(.easeInOut(duration: 0.2)) {
                    squishPhase = 0
                }
            }
        }
    }
}


/// Antigravity brand mark: a 4-point Gemini-inspired star/sparkle.
/// Pulses gently when `isAnimating` is true.
struct AntigravityLogoIcon: View {
    let size: CGFloat
    let color: Color
    var isAnimating: Bool = false

    @State private var pulse: Bool = false

    init(size: CGFloat = 16, color: Color = Color(red: 0.62, green: 0.48, blue: 0.98), isAnimating: Bool = false) {
        self.size = size
        self.color = color
        self.isAnimating = isAnimating
    }

    var body: some View {
        Canvas { context, canvasSize in
            let edge = min(canvasSize.width, canvasSize.height)
            let scale = edge / 100
            let xOffset = (canvasSize.width - edge) / 2
            let yOffset = (canvasSize.height - edge) / 2

            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: xOffset + x * scale, y: yOffset + y * scale)
            }

            var star = Path()
            star.move(to: pt(50, 6))
            star.addQuadCurve(to: pt(94, 50), control: pt(56, 44))
            star.addQuadCurve(to: pt(50, 94), control: pt(56, 56))
            star.addQuadCurve(to: pt(6, 50), control: pt(44, 56))
            star.addQuadCurve(to: pt(50, 6), control: pt(44, 44))
            star.closeSubpath()

            let fill = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [
                    Color(red: 0.42, green: 0.72, blue: 1.0),
                    color,
                    Color(red: 0.80, green: 0.52, blue: 0.98),
                ]),
                startPoint: pt(12, 12),
                endPoint: pt(88, 88)
            )
            context.fill(star, with: fill)

            let coreRadius: CGFloat = 9 * scale
            let coreRect = CGRect(
                x: xOffset + 50 * scale - coreRadius,
                y: yOffset + 50 * scale - coreRadius,
                width: coreRadius * 2,
                height: coreRadius * 2
            )
            context.fill(
                Path(ellipseIn: coreRect),
                with: .color(Color.white.opacity(isAnimating ? (pulse ? 0.92 : 0.45) : 0.78))
            )
        }
        .frame(width: size, height: size)
        .scaleEffect(isAnimating && pulse ? 1.08 : 0.94)
        .onAppear {
            guard isAnimating else { return }
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .onChange(of: isAnimating) { _, newValue in
            if newValue {
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            } else {
                withAnimation(.easeInOut(duration: 0.2)) {
                    pulse = false
                }
            }
        }
    }
}
