import SwiftUI

/// The Drop: a circle (r 9, centre 16,16 in a 28 pt box) with a tangent point
/// at (3, 3), which is the hotspot.
public struct DropShape: Shape {
    public init() {}
    public func path(in rect: CGRect) -> Path {
        let k = rect.width / 28
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        var path = Path()
        path.move(to: p(3, 3))
        path.addLine(to: p(18.43, 7.34))
        let c = p(16, 16)
        let a0 = atan2(7.34 - 16, 18.43 - 16)
        let a1 = atan2(18.43 - 16, 7.34 - 16)
        path.addArc(center: c, radius: 9 * k, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// Inner glyph for states that don't have a cursor-native badge: pause bars, check or "!".
struct BuddyGlyph: View {
    let state: BuddyState
    var body: some View {
        Group {
            switch state {
            case .paused, .waiting:
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 0.7).frame(width: 2, height: 6.5)
                    RoundedRectangle(cornerRadius: 0.7).frame(width: 2, height: 6.5)
                }
            case .error:
                Text("!").font(.system(size: 9.5, weight: .heavy))
            case .done:
                Image(systemName: "checkmark").font(.system(size: 7.5, weight: .heavy))
            default:
                EmptyView()
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.65), radius: 1.5)
        .position(x: Theme.Buddy.size * 0.44, y: Theme.Buddy.height * 0.48)
        .transition(.scale.combined(with: .opacity))
    }
}

/// The companion view driven by `SwoopCursor` and the overlay clock.
/// Tip sits at `SwoopCursorShape.tip(width: Theme.Buddy.size)`.
public struct BuddyView: View {
    public let state: BuddyState
    public var actionCue: BuddyModel.ActionCue? = nil
    public var confirming: Bool = false
    public var micLevel: Double = 0
    public var time: Double = 0
    public var clickPhase: Double? = nil
    public var burst: Double? = nil  // seconds since a done burst started

    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.colorSchemeContrast) private var envContrast

    public init(
        state: BuddyState,
        actionCue: BuddyModel.ActionCue? = nil,
        confirming: Bool = false,
        micLevel: Double = 0,
        time: Double = 0,
        clickPhase: Double? = nil,
        burst: Double? = nil
    ) {
        self.state = state
        self.actionCue = actionCue
        self.confirming = confirming
        self.micLevel = micLevel
        self.time = time
        self.clickPhase = clickPhase
        self.burst = burst
    }

    public static func mode(
        for state: BuddyState,
        actionCue: BuddyModel.ActionCue? = nil,
        confirming: Bool = false,
        clickPhase: Double? = nil
    ) -> SwoopCursor.Mode {
        if clickPhase != nil { return .click }
        switch state {
        case .idle: return .idle
        case .thinking: return .loading
        case .waiting: return confirming ? .normal : .busy
        case .working:
            switch actionCue {
            case .click: return .click
            case .typing: return .text
            case .dragging: return .drag
            case .waiting: return .busy
            case .pointing, .none: return .normal
            }
        case .listening, .paused, .error, .done:
            return .idle
        }
    }

    public var cursorMode: SwoopCursor.Mode {
        Self.mode(for: state, actionCue: actionCue, confirming: confirming, clickPhase: clickPhase)
    }

    var stateGlow: (Color, CGFloat, CGFloat)? {
        switch state {
        case .paused: return (Theme.Palette.hold.opacity(0.55), 7, 3)
        case .waiting where confirming: return (Theme.Palette.hold.opacity(0.55), 7, 3)
        case .error: return (Theme.Palette.cutaway.opacity(0.5), 7, 3)
        case .done: return (Theme.Palette.landed.opacity(0.4), 6, 2)
        default: return nil
        }
    }

    public var body: some View {
        let reduce = Theme.Motion.reduce || envReduceMotion
        let highContrast = Theme.Accessibility.increaseContrast || envContrast == .increased
        let w = Theme.Buddy.size
        let h = Theme.Buddy.height
        let mode = cursorMode
        let glow = stateGlow
        let showGlyph = (state == .paused) || (state == .waiting && confirming) || state == .error || state == .done

        return SwoopCursor(mode: mode, width: w, time: time, clickPhase: clickPhase ?? 0.5)
            .background { rings(reduce: reduce, highContrast: highContrast, width: w, height: h) }
            .overlay {
                if showGlyph {
                    BuddyGlyph(state: state)
                }
            }
            .frame(width: w, height: h)
            .shadow(color: glow?.0 ?? .clear, radius: glow?.1 ?? 0, y: glow?.2 ?? 0)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func rings(reduce: Bool, highContrast: Bool, width w: CGFloat, height h: CGFloat) -> some View {
        let bodyCenter = CGPoint(x: w * 0.44, y: h * 0.48)
        ZStack {
            if state == .listening {
                let lv = micLevel
                let ringScale: CGFloat = reduce ? 1.3 : CGFloat(1 + lv * 0.9)
                let ringAlpha: Double = reduce ? max(0.35, 0.25 + lv * 0.55) : 0.65
                Circle().stroke(Theme.Palette.canopy, lineWidth: highContrast ? 2.2 : 1.6)
                    .frame(width: 24, height: 24)
                    .scaleEffect(ringScale)
                    .opacity(ringAlpha)
                    .position(bodyCenter)
                if !reduce {
                    Circle().stroke(Theme.Palette.canopy, lineWidth: highContrast ? 1.8 : 1.2)
                        .frame(width: 24, height: 24)
                        .scaleEffect(CGFloat(1.3 + lv * 1.3))
                        .opacity(0.28)
                        .position(bodyCenter)
                }
            }
            if let b = burst, b < 0.6 {
                let progress = b / 0.6
                Circle().stroke(Theme.Palette.landed, lineWidth: highContrast ? 2.6 : 2)
                    .frame(width: 22, height: 22)
                    .scaleEffect(reduce ? 1.25 : CGFloat(0.6 + 1.6 * progress))
                    .opacity(reduce ? 0.6 * (1 - progress) : 0.5 * (1 - progress))
                    .position(bodyCenter)
            }
        }
    }
}

/// Capsule under the buddy: state dot, word, stop button.
public struct LabelPill: View {
    public let state: BuddyState
    public let text: String
    public var time: Double = 0
    public var onStop: () -> Void

    public init(state: BuddyState, text: String, time: Double = 0, onStop: @escaping () -> Void) {
        self.state = state
        self.text = text
        self.time = time
        self.onStop = onStop
    }

    public var body: some View {
        HStack(spacing: 7) {
            Circle().fill(state.dot).frame(width: 6, height: 6)
                .opacity(state == .listening ? 0.55 + 0.45 * cos(2 * .pi * time / 1.2) : 1)
            labelText
            Button(action: onStop) {
                ZStack {
                    Circle().fill(Theme.Palette.ink.opacity(0.10))
                    RoundedRectangle(cornerRadius: 1.5).fill(Theme.Palette.ink).frame(width: 7, height: 7)
                }
                .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop task")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 26)
        .floatingSurface(Capsule(), material: .ultraThinMaterial)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Swoopdrop, \(text)")
    }

    @ViewBuilder var labelText: some View {
        let t = Text(text).font(Theme.Typography.label).foregroundStyle(Theme.Palette.ink)
        if state == .thinking && !Theme.Motion.reduce {
            let phase = time.truncatingRemainder(dividingBy: 1.1) / 1.1
            t.overlay(
                LinearGradient(stops: [.init(color: .clear, location: max(0, phase - 0.25)),
                                       .init(color: Theme.Palette.sky, location: phase),
                                       .init(color: .clear, location: min(1, phase + 0.25))],
                               startPoint: .leading, endPoint: .trailing)
                    .mask(t)
            )
        } else {
            t.contentTransition(.interpolate)
        }
    }
}

/// Countdown ring + summary + Cancel / Now. Replaces the label pill.
public struct ConfirmPill: View {
    public let summary: String
    public let remaining: Double
    public let total: Double
    public var hovering = false
    public var onApprove: () -> Void
    public var onCancel: () -> Void

    public init(summary: String, remaining: Double, total: Double, hovering: Bool = false,
                onApprove: @escaping () -> Void, onCancel: @escaping () -> Void)
    {
        self.summary = summary
        self.remaining = remaining
        self.total = total
        self.hovering = hovering
        self.onApprove = onApprove
        self.onCancel = onCancel
    }

    public var body: some View {
        let secs = Int(remaining.rounded(.up))
        HStack(spacing: 8) {
            ZStack {
                Circle().stroke(hovering ? Theme.Palette.hold.opacity(0.2) : Theme.Palette.ink.opacity(0.12), lineWidth: 2.2)
                Circle().trim(from: 0, to: total > 0 ? remaining / total : 0)
                    .stroke(Theme.Palette.hold, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(secs)").font(Theme.Typography.monoStrong).foregroundStyle(Theme.Palette.ink)
            }
            .frame(width: 22, height: 22)
            Text(summary).font(Theme.Typography.label).foregroundStyle(Theme.Palette.ink).lineLimit(1)
            Text("in \(secs) s").font(Theme.Typography.callout.monospacedDigit()).foregroundStyle(Theme.Palette.ink2)
            Rectangle().fill(Theme.Palette.hairlineStrong).frame(width: 0.5, height: 18)
            Button("Cancel", action: onCancel)
                .buttonStyle(PillTextButton(color: Theme.Palette.ink, filled: true))
                .keyboardShortcut(.cancelAction)
            Button("Now", action: onApprove)
                .buttonStyle(PillTextButton(color: Theme.Palette.canopy, filled: false))
                .keyboardShortcut(.defaultAction)
        }
        .padding(.leading, 6)
        .padding(.trailing, 6)
        .frame(height: 34)
        .floatingSurface(Capsule(), material: .ultraThinMaterial)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Swoopdrop wants to \(summary.lowercased()) in \(secs) seconds")
        .accessibilityAction(named: "Cancel", onCancel)
        .accessibilityAction(named: "Do it now", onApprove)
    }
}

struct PillTextButton: ButtonStyle {
    let color: Color
    let filled: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Typography.label)
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(filled ? Theme.Palette.ink.opacity(configuration.isPressed ? 0.14 : 0.07) : .clear))
            .contentShape(Capsule())
    }
}

/// Rounded bubble with a tail toward the buddy.
public struct BubbleShape: Shape {
    public var tailOnLeft: Bool
    public func path(in r: CGRect) -> Path {
        let tail: CGFloat = 8
        let rect = CGRect(x: tailOnLeft ? r.minX + tail : r.minX, y: r.minY, width: r.width - tail, height: r.height)
        var p = Path(roundedRect: rect, cornerRadius: min(Theme.Radius.bubble, rect.height / 2), style: .continuous)
        let cy = r.midY
        if tailOnLeft {
            p.move(to: CGPoint(x: rect.minX + 1, y: cy - 5))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: cy), control: CGPoint(x: rect.minX - 2, y: cy - 1))
            p.addQuadCurve(to: CGPoint(x: rect.minX + 1, y: cy + 5), control: CGPoint(x: rect.minX - 2, y: cy + 1))
        } else {
            p.move(to: CGPoint(x: rect.maxX - 1, y: cy - 5))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: cy), control: CGPoint(x: rect.maxX + 2, y: cy - 1))
            p.addQuadCurve(to: CGPoint(x: rect.maxX - 1, y: cy + 5), control: CGPoint(x: rect.maxX + 2, y: cy + 1))
        }
        return p
    }
}

public struct SpeechBubble: View {
    public let bubble: BuddyModel.Bubble
    public let time: Double
    public let tailOnLeft: Bool

    public var body: some View {
        let shown = String(bubble.text.prefix(bubble.visible(at: time)))
        HStack(spacing: 1) {
            Text(shown)
                .font(Theme.Typography.bubble)
                .foregroundStyle(bubble.style == .transcript ? Theme.Palette.ink2 : Theme.Palette.ink)
            if bubble.style == .transcript {
                Rectangle().fill(Theme.Palette.canopy).frame(width: 1.5, height: 15)
                    .opacity(time.truncatingRemainder(dividingBy: 1) < 0.5 ? 1 : 0)
            }
        }
        .lineLimit(4)
        .frame(maxWidth: 240 - 24, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 9)
        .padding(.leading, 12 + (tailOnLeft ? 8 : 0))
        .padding(.trailing, 12 + (tailOnLeft ? 0 : 8))
        .floatingSurface(BubbleShape(tailOnLeft: tailOnLeft), material: .regularMaterial)
        .opacity(bubble.opacity(at: time))
        .offset(y: -4 * (1 - bubble.opacity(at: time)))
        .accessibilityHidden(true)
    }
}
