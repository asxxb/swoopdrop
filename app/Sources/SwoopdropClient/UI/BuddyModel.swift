import AppKit
import Combine
import SwoopdropCore
import QuartzCore
import SwiftUI

/// State of the companion and everything around it (label pill, bubble,
/// confirmation pill, ink). Positions are Quartz global points. Advanced by
/// `OverlayController` while animating; views read `pose` and published fields.
public final class BuddyModel: ObservableObject {
    public struct Pose: Equatable {
        public var tip: CGPoint = .zero
        public var tilt: Double = 0
        public var scale: Double = 1
        public var trail: [TrailDot] = []
        public var shake: CGFloat = 0
    }

    public struct TrailDot: Equatable, Identifiable {
        public var id: Int
        public var point: CGPoint
        public var size: CGFloat
        public var alpha: Double
    }

    public struct Bubble: Equatable {
        public enum Style: Equatable { case transcript, say }
        public var text: String
        public var style: Style
        public var start: Double
        public var expiresAt: Double?
        public var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        public init(text: String, style: Style, start: Double, expiresAt: Double? = nil) {
            self.text = text
            self.style = style
            self.start = start
            self.expiresAt = expiresAt
        }

        /// Characters visible at `time` (type-on 22 ms per char, capped 0.9 s).
        public func visible(at time: Double) -> Int {
            guard style == .say else { return text.count }
            let per = min(0.022, 0.9 / Double(max(1, text.count)))
            return min(text.count, max(0, Int((time - start) / per)))
        }
        public func expired(at time: Double) -> Bool {
            if isEmpty { return true }
            if let expiresAt, time > expiresAt { return true }
            if style == .transcript { return time > start + 1.0 }
            let typed = min(0.9, 0.022 * Double(text.count))
            let words = Double(text.split(separator: " ").count)
            return time > start + typed + 3 + 0.04 * words + Theme.Duration.slow
        }
        public func opacity(at time: Double) -> Double {
            guard style == .say else { return 1 }
            let typed = min(0.9, 0.022 * Double(text.count))
            let words = Double(text.split(separator: " ").count)
            let fadeStart = start + typed + 3 + 0.04 * words
            return time < fadeStart ? 1 : max(0, 1 - (time - fadeStart) / Theme.Duration.slow)
        }
    }

    public struct Confirm: Equatable {
        public var id: String
        public var summary: String
        public var total: Double
        public var start: Double
        public var pausedFor: Double = 0
        public var hoverStart: Double?
        public func remaining(at time: Double) -> Double {
            let paused = pausedFor + (hoverStart.map { time - $0 } ?? 0)
            return max(0, total - (time - start - paused))
        }
    }

    /// A drawing on the overlay. Shapes: circle, rect (inspect), highlight,
    /// arrow (from `rect.origin` to `end`), label (a bubble next to `rect`),
    /// text. Fades out over its last `fade` seconds.
    public struct Ink: Identifiable, Equatable {
        public var id = UUID()
        public var shape: String
        public var rect: CGRect  // global points
        public var color: Color
        public var until: Double
        public var text: String?
        /// Arrow head, global points.
        public var end: CGPoint?
        /// Draw only inside these rects (the target app's windows, global
        /// points); nil draws anywhere.
        public var clip: [CGRect]?
        public var fade: Double = 0.8

        public func opacity(at t: Double) -> Double {
            guard fade > 0 else { return t < until ? 1 : 0 }
            return max(0, min(1, (until - t) / fade))
        }
    }

    /// How long Guide ink and points stay up (seconds), fading at the end.
    public static let guideInkSeconds = 6.0

    public enum ActionCue: Equatable, Sendable {
        case pointing, click, typing, dragging, waiting
    }

    @Published public var state: BuddyState = .idle
    @Published public var labelText: String = ""
    @Published public var actionCue: ActionCue? = nil {
        didSet {
            if actionCue != oldValue { onNeedStep?() }
        }
    }
    @Published public private(set) var pose = Pose()
    @Published public private(set) var effectTime: Double = 0
    @Published public var bubble: Bubble?
    @Published public var confirm: Confirm?
    @Published public var micLevel: Double = 0
    @Published public var ink: [Ink] = []
    @Published public var visible = true {
        didSet {
            if visible != oldValue {
                onNeedStep?()
                onNeedFollow?()
            }
        }
    }
    @Published public private(set) var burstStart: Double?
    @Published public private(set) var ripple: (point: CGPoint, time: Double)? {
        didSet {}
    }

    public private(set) var clockTime: Double = 0

    public var followPointer = true {
        didSet {
            if followPointer && !oldValue {
                cursorSettled = false
                onNeedFollow?()
            } else if !followPointer {
                cursorSettled = true
                velocity = .zero
                onNeedFollow?()
            }
        }
    }
    /// Global frame of the visible pill (for click routing), set by the view.
    public var pillRect: CGRect?
    public var onStop: (() -> Void)?
    public var onConfirm: ((String, Bool) -> Void)?
    var onNeedStep: (() -> Void)?
    var onNeedFollow: (() -> Void)?

    var flight: Flight?
    var flightRippleOnLand = true
    var landing: [(Double, () -> Void)] = []
    var velocity = CGPoint.zero
    var cursorSettled = true
    var lastAdvance: Double = 0
    var lastFollow: Double = 0
    var lastStateChange: Double = 0
    var errorStart: Double?
    var stateReset: Double?
    var rawLevel: Double = 0

    /// True when the overlay panel actually has something to draw on screen.
    /// Empty or stale transcripts never count.
    public var hasVisibleContent: Bool { hasVisibleContent(at: Self.now) }

    public func hasActiveBubble(at t: Double = BuddyModel.now) -> Bool {
        guard let b = bubble else { return false }
        return !b.isEmpty && !b.expired(at: t)
    }

    public func hasVisibleContent(at t: Double) -> Bool {
        visible || hasActiveBubble(at: t) || !ink.isEmpty || !pose.trail.isEmpty || ripple != nil
    }

    /// True while the companion has active 60 Hz motion, timed effects, or a live animated state.
    public var isAnimating: Bool { isAnimating(at: Self.now) }

    public func clickPhase(at t: Double = BuddyModel.now) -> Double? {
        guard let r = ripple else { return nil }
        let phase = (t - r.time) / 0.6
        guard phase >= 0, phase <= 1 else { return nil }
        return phase
    }

    public func isAnimating(at t: Double) -> Bool {
        if flight != nil || tracePath != nil || !landing.isEmpty { return true }
        if ripple != nil || burstStart != nil || errorStart != nil || stateReset != nil { return true }
        if confirm != nil || hasActiveBubble(at: t) || !ink.isEmpty || holdUntil != nil { return true }
        if rawLevel > 0.002 || micLevel > 0.002 { return true }
        if state == .listening || state == .thinking { return true }
        if (state == .waiting && confirm == nil) || (state == .working && actionCue == .waiting) { return true }
        return false
    }

    /// True when idle cursor-following is allowed for the companion.
    public func canFollowPointer(at t: Double = BuddyModel.now) -> Bool {
        followPointer && visible && state != .working && state != .waiting
            && !(holdUntil.map { t < $0 } ?? false) && flight == nil && tracePath == nil
    }

    public init() {
        let p = Displays.pointer
        pose.tip = CGPoint(x: p.x + Theme.Buddy.restOffset.width, y: p.y + Theme.Buddy.restOffset.height)
    }

    public static var now: Double { CACurrentMediaTime() }

    // MARK: - Commands from the session

    public func setLabel(_ label: String, detail: String? = nil) {
        let s = BuddyState(label: label)
        set(state: s, text: s == .working ? String((detail ?? label).prefix(28)) : (s == .idle ? "" : label))
    }

    public func set(state s: BuddyState, text: String? = nil) {
        let changed = s != state
        let newText = text ?? s.word
        if changed { state = s }
        if s != .working, actionCue != nil { actionCue = nil }
        if newText != labelText { labelText = newText }
        if changed {
            lastStateChange = Self.now
            Announcer.shared.announce("Swoopdrop is \(labelText.isEmpty ? "idle" : labelText)")
        }
        errorStart = s == .error ? Self.now : nil
        if s == .done {
            burstStart = Self.now
            clearTranscript()
        } else if s == .idle {
            if burstStart != nil { burstStart = nil }
            if pillRect != nil { pillRect = nil }
            clearTranscript()
        } else if s == .error {
            clearTranscript()
        }
        stateReset = (s == .error || s == .done) ? Self.now + 4 : nil
        if s != .waiting, let c = confirm {
            // Never drop a pending confirmation silently: the brain is blocked
            // on the reply. Leaving the waiting state answers no.
            confirm = nil
            onConfirm?(c.id, false)
        }
        onNeedStep?()
    }

    public func showError(_ text: String) { set(state: .error, text: String(text.prefix(40))) }

    public func say(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        bubble = Bubble(text: clean, style: .say, start: Self.now)
        onNeedStep?()
    }

    public func transcript(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            clearTranscript()
            return
        }
        bubble = Bubble(text: clean, style: .transcript, start: Self.now)
        onNeedStep?()
    }

    /// Arm an upper bound (default 1 s) for an in-flight transcript to clear.
    public func expireTranscript(within seconds: Double = 1.0) {
        guard var b = bubble, b.style == .transcript else { return }
        let deadline = Self.now + max(0, seconds)
        b.expiresAt = b.expiresAt.map { min($0, deadline) } ?? deadline
        bubble = b
        onNeedStep?()
    }

    public func clearTranscript() {
        guard bubble?.style == .transcript || bubble?.isEmpty == true else { return }
        bubble = nil
        onNeedStep?()
    }

    public func requestConfirm(id: String, summary: String, countdown: Double) {
        confirm = Confirm(id: id, summary: summary, total: max(1, countdown), start: Self.now)
        set(state: .waiting, text: "Waiting for you")
        Announcer.shared.announce("Swoopdrop wants to \(summary.lowercased()) in \(Int(countdown)) seconds", high: true)
    }

    public func answerConfirm(_ approved: Bool) {
        guard let c = confirm else { return }
        confirm = nil
        onConfirm?(c.id, approved)
        set(state: approved ? .working : .idle)
    }

    public func hoverConfirm(_ inside: Bool) {
        guard var c = confirm else { return }
        let t = Self.now
        if inside, c.hoverStart == nil { c.hoverStart = t }
        if !inside, let h = c.hoverStart { c.pausedFor += t - h; c.hoverStart = nil }
        if c != confirm { confirm = c }
        onNeedStep?()
    }

    public func setMicLevel(_ level: Double) {
        rawLevel = min(1, max(0, level))
        if rawLevel > 0.002 || micLevel > 0.002 { onNeedStep?() }
    }

    public func draw(_ i: Ink) {
        ink.append(i)
        if ink.count > 24 { ink.removeFirst(ink.count - 24) }
        onNeedStep?()
    }

    /// `clear`, and Esc: every drawing goes at once.
    public func clearInk() {
        if !ink.isEmpty { ink.removeAll() }
        holdUntil = nil
        tracePath = nil
        onNeedStep?()
    }

    /// While set and in the future, the companion stays where it landed
    /// instead of following the pointer (a Guide point).
    public private(set) var holdUntil: Double?

    /// Guide: fly to a target and stay there for `hold` seconds. The user's
    /// real pointer never moves: only the overlay does.
    public func point(to target: CGPoint, hold: Double = BuddyModel.guideInkSeconds) {
        actionCue = .pointing
        fly(to: target, rippleOnLand: false)
        holdUntil = Self.now + hold + (flight?.duration ?? 0)
        onNeedStep?()
    }

    /// Fly the tip to a global point; `then` runs 50 ms after landing (the click).
    public func fly(to target: CGPoint, rippleOnLand: Bool = true, then: (() -> Void)? = nil) {
        let t = Self.now
        holdUntil = nil
        if Theme.Motion.reduce {
            if pose.tip != target { pose.tip = target }
            flight = nil
            flightRippleOnLand = false
            if rippleOnLand { clickRipple(at: target, time: t) }
            if let then { landing.append((t + 0.15, then)) }
            onNeedStep?()
            return
        }
        flight = Flight.plan(from: pose.tip, to: target, at: t)
        flightRippleOnLand = rippleOnLand
        if let then, let f = flight { landing.append((f.startTime + f.duration + 0.05, then)) }
        onNeedStep?()
    }

    /// Ink: fly to the start of `points`, then move along them for `duration`
    /// seconds, like a hand holding the pen. Returns when the ink starts
    /// (seconds from now). Reduce Motion: no flight, no trace, 0.
    @discardableResult
    public func trace(_ points: [CGPoint], duration: Double) -> Double {
        guard let first = points.first, !Theme.Motion.reduce else { return 0 }
        fly(to: first, rippleOnLand: false)
        let t = Self.now
        let begin = (flight.map { $0.startTime + $0.duration } ?? t) + 0.05
        tracePath = (points, begin, duration)
        holdUntil = begin + duration + 1.5
        onNeedStep?()
        return begin - t
    }

    var tracePath: (points: [CGPoint], start: Double, duration: Double)?

    /// Async variant for the executor: returns once the Drop has landed.
    public func flyAndLand(to target: CGPoint) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { self.fly(to: target) { c.resume() } }
        }
    }

    public func clickRipple(at p: CGPoint, time t: Double = BuddyModel.now) {
        ripple = (p, t)
        onNeedStep?()
    }

    private func stepSpring(toward pointer: CGPoint, pose p: inout Pose, dt: Double) {
        let target = CGPoint(x: pointer.x + Theme.Buddy.restOffset.width, y: pointer.y + Theme.Buddy.restOffset.height)
        var remaining = max(0, dt)
        let subStep = 1.0 / 60
        while remaining > 0 {
            let h = min(subStep, remaining)
            remaining -= h
            let dx = target.x - p.tip.x, dy = target.y - p.tip.y
            if hypot(dx, dy) < 0.5 && hypot(velocity.x, velocity.y) < 0.5 {
                p.tip = target
                velocity = .zero
                cursorSettled = true
                p.trail = []
                return
            }
            cursorSettled = false
            let k = 120.0, damp = 2 * sqrt(k) * 0.72
            let ax = k * dx - damp * velocity.x
            let ay = k * dy - damp * velocity.y
            velocity = CGPoint(x: velocity.x + ax * h, y: velocity.y + ay * h)
            p.tip = CGPoint(x: p.tip.x + velocity.x * h, y: p.tip.y + velocity.y * h)
        }
        p.trail = []
    }

    /// Low-rate cursor-following step used outside the 60 Hz animation loop.
    public func followStep(pointer: CGPoint, now t: Double = BuddyModel.now) {
        guard canFollowPointer(at: t) else {
            cursorSettled = true
            velocity = .zero
            return
        }
        let dt = lastFollow == 0 ? 1.0 / 10 : max(1.0 / 60, min(0.15, t - lastFollow))
        lastFollow = t
        clockTime = t
        var p = pose
        stepSpring(toward: pointer, pose: &p, dt: dt)
        if p != pose { pose = p }
    }

    // MARK: - Frame step

    public func advance(pointer: CGPoint, now t: Double = BuddyModel.now) {
        let dt = lastAdvance == 0 ? 1.0 / 60 : max(0, min(0.05, t - lastAdvance))
        lastAdvance = t
        lastFollow = t
        clockTime = t
        var p = pose
        // mic level: 40 ms attack, 180 ms release
        let tau = rawLevel > micLevel ? 0.04 : 0.18
        let lv = micLevel + (rawLevel - micLevel) * (1 - exp(-dt / tau))
        if abs(lv - micLevel) > 0.002 {
            micLevel = lv
        } else if rawLevel <= 0.002 && micLevel != 0 {
            micLevel = 0
        }

        if let tr = tracePath, t >= tr.start, flight.map({ $0.finished(at: t) }) ?? true {
            flight = nil  // landed on the pen's start
            let done = t >= tr.start + tr.duration
            p.tip = (done ? tr.points.last : Polyline.point(tr.points, at: (t - tr.start) / max(tr.duration, 0.01))) ?? p.tip
            p.trail = []
            p.tilt = 0
            p.scale = 1
            if done { tracePath = nil }
        } else if let f = flight {
            let pz = f.pose(at: t)
            p.tip = pz.point
            p.tilt = pz.tilt
            p.scale = pz.scale
            p.trail = f.trail(at: t).enumerated().map { TrailDot(id: $0.offset, point: $0.element.0, size: $0.element.1, alpha: $0.element.2) }
            if f.finished(at: t) {
                let rippleOnLand = flightRippleOnLand
                flight = nil
                flightRippleOnLand = false
                p.trail = []
                p.tilt = 0
                p.scale = 1
                if rippleOnLand { clickRipple(at: f.end, time: t) }
            }
        } else if followPointer && state != .working && state != .waiting && !(holdUntil.map { t < $0 } ?? false) {
            stepSpring(toward: pointer, pose: &p, dt: dt)
        } else {
            cursorSettled = true
        }
        // landing callbacks
        if !landing.isEmpty {
            let due = landing.filter { $0.0 <= t }
            landing.removeAll { $0.0 <= t }
            due.forEach { $0.1() }
        }
        // error shake: 3 cycles, 6 pt, 0.4 s
        if let e = errorStart, t - e < 0.4, !Theme.Motion.reduce {
            p.shake = 6 * sin((t - e) / 0.4 * 3 * 2 * .pi) * (1 - (t - e) / 0.4)
        } else {
            p.shake = 0
            if let e = errorStart, t - e >= 0.4 { errorStart = nil }
        }
        if let r = stateReset, t > r { stateReset = nil; set(state: .idle, text: "") }
        if let b = bubble, b.expired(at: t) { bubble = nil }
        if let c = confirm, c.remaining(at: t) <= 0 { answerConfirm(false) }  // time-out means no
        if ink.contains(where: { $0.until < t }) { ink.removeAll { $0.until < t } }
        if let h = holdUntil, t >= h { holdUntil = nil; velocity = .zero }
        if let r = ripple, t - r.time > 0.6 { ripple = nil }
        if let b = burstStart, t - b > 0.7 { burstStart = nil }
        if p != pose { pose = p }
        let countingConfirm = confirm.map { $0.hoverStart == nil } ?? false
        let needsEffectTime = !ink.isEmpty || ripple != nil || burstStart != nil || hasActiveBubble(at: t)
            || countingConfirm || state == .listening || state == .thinking
            || (state == .waiting && confirm == nil) || (state == .working && actionCue == .waiting)
        if needsEffectTime && effectTime != t { effectTime = t }
    }
}

/// VoiceOver announcements, throttled to one per 1.5 s (high priority skips the throttle).
public final class Announcer {
    public static let shared = Announcer()
    var last: Double = 0
    public func announce(_ text: String, high: Bool = false) {
        let t = CACurrentMediaTime()
        guard high || t - last > 1.5 else { return }
        last = t
        let priority: NSAccessibilityPriorityLevel = high ? .high : .medium
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: priority.rawValue])
    }
}
