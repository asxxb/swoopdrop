import SwiftUI

/// Cursor outline traced by eye from the reference image (584 x 554 units).
/// The path is the outer edge: every stroke is drawn inside it, so `tip`
/// stays the outermost visible point of the nose (glow excluded).
public struct SwoopCursorShape: Shape {
    public static let designSize = CGSize(width: 584, height: 554)
    public static let aspect = designSize.height / designSize.width

    public init() {}

    /// Image coordinates to design coordinates.
    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x - 437, y: y - 195)
    }

    /// The nose curve that holds the tip.
    private static let nose = (p(437, 240), p(437, 215), p(460, 195), p(490, 195))

    /// Point on the nose furthest toward the top-left, in design units.
    public static let designTip: CGPoint = {
        let (a, b, c, d) = nose
        var best = a
        for i in 0...1000 {
            let t = CGFloat(i) / 1000, u = 1 - t
            let k0 = u * u * u, k1 = 3 * u * u * t, k2 = 3 * u * t * t, k3 = t * t * t
            let point = CGPoint(x: k0 * a.x + k1 * b.x + k2 * c.x + k3 * d.x,
                                y: k0 * a.y + k1 * b.y + k2 * c.y + k3 * d.y)
            if point.x + point.y < best.x + best.y { best = point }
        }
        return best
    }()

    /// Tip as a unit point of the view frame. Use as the scale/rotation anchor.
    public static let unitTip = UnitPoint(x: designTip.x / designSize.width,
                                          y: designTip.y / designSize.height)

    /// Tip inside a frame of the given width, measured from its top-left.
    public static func tip(width: CGFloat) -> CGPoint {
        let s = width / designSize.width
        return CGPoint(x: designTip.x * s, y: designTip.y * s)
    }

    /// Where to put the view's center so that the tip lands on `target`.
    public static func center(forTip target: CGPoint, width: CGFloat) -> CGPoint {
        let t = tip(width: width)
        return CGPoint(x: target.x + width / 2 - t.x,
                       y: target.y + width * aspect / 2 - t.y)
    }

    public func path(in rect: CGRect) -> Path {
        let s = min(rect.width / Self.designSize.width,
                    rect.height / Self.designSize.height)
        func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let d = Self.p(x, y)
            return CGPoint(x: rect.minX + d.x * s, y: rect.minY + d.y * s)
        }
        var path = Path()
        path.move(to: q(445, 272))
        path.addCurve(to: q(437, 240), control1: q(440, 258), control2: q(437, 250))
        path.addCurve(to: q(490, 195), control1: q(437, 215), control2: q(460, 195))
        path.addCurve(to: q(560, 212), control1: q(515, 195), control2: q(535, 201))
        path.addCurve(to: q(965, 440), control1: q(700, 275), control2: q(880, 380))
        path.addCurve(to: q(1021, 508), control1: q(1000, 465), control2: q(1021, 485))
        path.addCurve(to: q(965, 555), control1: q(1021, 535), control2: q(1000, 551))
        path.addLine(to: q(865, 568))
        path.addCurve(to: q(795, 610), control1: q(830, 573), control2: q(818, 585))
        path.addLine(to: q(697, 728))
        path.addCurve(to: q(652, 749), control1: q(682, 744), control2: q(670, 749))
        path.addCurve(to: q(605, 710), control1: q(628, 749), control2: q(615, 736))
        path.closeSubpath()
        return path
    }
}

/// The companion cursor. It owns no timers or animations: the caller passes
/// `time` from the overlay clock and `clickPhase` for the click.
public struct SwoopCursor: View {
    public enum Mode: CaseIterable, Sendable {
        case idle, normal, click, loading, text, drag, busy
    }

    public var mode: Mode = .idle
    public var width: CGFloat = 28
    /// Seconds from the overlay clock. Used by loading and busy only.
    public var time: Double = 0
    /// 0...1 through a click. Used by click only.
    public var clickPhase: Double = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    public init(mode: Mode = .idle, width: CGFloat = 28, time: Double = 0, clickPhase: Double = 0) {
        self.mode = mode
        self.width = width
        self.time = time
        self.clickPhase = clickPhase
    }

    private var height: CGFloat { width * SwoopCursorShape.aspect }
    private var highContrast: Bool { contrast == .increased }

    private var press: CGFloat {
        guard !reduceMotion else { return 1 }
        switch mode {
        case .click: return 1 - 0.12 * CGFloat(sin(.pi * min(max(clickPhase, 0), 1)))
        case .drag: return 0.92
        default: return 1
        }
    }

    public var body: some View {
        cursorBody
            .frame(width: width, height: height)
            .scaleEffect(press, anchor: SwoopCursorShape.unitTip)
            .overlay(alignment: .topLeading) { decoration }
    }

    private var cursorBody: some View {
        let shape = SwoopCursorShape()
        let rim = width * (highContrast ? 0.12 : 0.09)
        let edge = max(width * 0.03, highContrast ? 1.5 : 0.75)

        // Strokes are centered on the path and then clipped, so only the
        // inner half shows: twice the wanted width.
        return ZStack {
            shape.fill(RadialGradient(colors: [Color(white: 0.04), Color(white: 0.22)],
                                      center: .center,
                                      startRadius: 0,
                                      endRadius: width * 0.55))
            if !highContrast {
                shape.stroke(Color.white.opacity(0.7), lineWidth: rim * 3)
                    .blur(radius: width * 0.06)
            }
            shape.stroke(Color.white, lineWidth: (rim + edge) * 2)
            // Thin dark outer edge keeps it visible on white backgrounds.
            shape.stroke(Color.black.opacity(highContrast ? 1 : 0.6), lineWidth: edge * 2)
        }
        .clipShape(shape)
        .compositingGroup()
        .shadow(color: .white.opacity(highContrast ? 0 : 0.6), radius: width * 0.1)
        .shadow(color: .black.opacity(0.3), radius: width * 0.08)
    }

    @ViewBuilder private var decoration: some View {
        let tip = SwoopCursorShape.tip(width: width)
        let badge = CGPoint(x: width * 1.02, y: height * 1.02)
        let size = width * 0.42

        switch mode {
        case .idle, .normal:
            EmptyView()
        case .click:
            let phase = reduceMotion ? 0.5 : min(max(clickPhase, 0), 1)
            ring(Circle(), lineWidth: 1.5)
                .frame(width: width * (0.3 + 0.7 * phase), height: width * (0.3 + 0.7 * phase))
                .opacity(reduceMotion ? 1 : 1 - phase)
                .position(tip)
        case .loading:
            ring(Circle().trim(from: 0, to: 0.7), lineWidth: 2)
                .frame(width: size, height: size)
                .rotationEffect(.degrees(reduceMotion ? 0 : time * 360))
                .position(badge)
        case .busy:
            ZStack {
                ring(Circle().trim(from: 0.05, to: 0.35), lineWidth: 2)
                ring(Circle().trim(from: 0.55, to: 0.85), lineWidth: 2)
            }
            .frame(width: size, height: size)
            .rotationEffect(.degrees(reduceMotion ? 0 : time * 180))
            .position(badge)
        case .text:
            ring(IBeam(), lineWidth: 1.5)
                .frame(width: size * 0.6, height: size)
                .position(badge)
        case .drag:
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 0.75))
                    .frame(width: width * (0.14 - 0.03 * CGFloat(i)),
                           height: width * (0.14 - 0.03 * CGFloat(i)))
                    .opacity(highContrast ? 1 : 0.9 - 0.25 * Double(i))
                    .position(x: badge.x + width * 0.14 * CGFloat(i),
                              y: badge.y + width * 0.14 * CGFloat(i))
            }
        }
    }

    /// A white line over a wider dark one, readable on any background.
    private func ring<S: Shape>(_ shape: S, lineWidth: CGFloat) -> some View {
        let extra: CGFloat = highContrast ? 1 : 0
        return ZStack {
            shape.stroke(Color.black.opacity(0.6),
                         style: StrokeStyle(lineWidth: lineWidth + 2 + extra, lineCap: .round))
            shape.stroke(Color.white,
                         style: StrokeStyle(lineWidth: lineWidth + extra, lineCap: .round))
        }
    }
}

private struct IBeam: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return path
    }
}
