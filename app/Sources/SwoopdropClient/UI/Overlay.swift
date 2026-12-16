import AppKit
import SwiftUI

/// Transparent panel covering one screen at screen-saver level. Click-through
/// everywhere except over a pill (stop, cancel, now): `OverlayController`
/// turns mouse events on only while the pointer is over one. Never activates
/// Swoopdrop. `sharingType = .none` keeps it out of ScreenCaptureKit unless the
/// user lets the model see Swoopdrop.
final class OverlayPanel: NSPanel {
    let displayID: CGDirectDisplayID

    init(screen: NSScreen, displayID: CGDirectDisplayID) {
        self.displayID = displayID
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        sharingType = .none
        setFrame(screen.frame, display: false)
    }
    /// Drive mode lets clicks through this window only while it ignores mouse events.
    override var ignoresMouseEvents: Bool {
        didSet { OwnWindows.set(windowNumber, ignoresMouseEvents: ignoresMouseEvents) }
    }
    override var canBecomeKey: Bool { true }  // Return / Esc on the confirmation pill
    override var canBecomeMain: Bool { false }
}

struct PillFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let n = nextValue()
        if !n.isNull { value = n }
    }
}

/// Everything drawn on one screen: ink, trail, ripple, buddy, bubble, pill.
struct OverlayRootView: View {
    @ObservedObject var model: BuddyModel
    /// Quartz origin of this screen (global points, top-left).
    let origin: CGPoint
    let size: CGSize

    func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - origin.x, y: p.y - origin.y) }
    func isTipOnScreen(_ localTip: CGPoint) -> Bool {
        CGRect(origin: .zero, size: size).insetBy(dx: -80, dy: -80).contains(localTip)
    }

    var body: some View {
        let pose = model.pose
        let t = model.effectTime
        let tip = local(pose.tip)
        let center = SwoopCursorShape.center(forTip: tip, width: Theme.Buddy.size)
        let onThisScreen = isTipOnScreen(tip)
        ZStack(alignment: .topLeading) {
            if model.hasVisibleContent {
                Color.clear
                if !model.ink.isEmpty { InkLayer(inks: model.ink, origin: origin, time: t) }
                if !pose.trail.isEmpty && !Theme.Motion.reduce {
                    Canvas { ctx, _ in
                        for d in pose.trail {
                            let p = local(d.point)
                            let halo = d.size + 1.5
                            ctx.fill(Path(ellipseIn: CGRect(x: p.x - halo / 2, y: p.y - halo / 2, width: halo, height: halo)),
                                     with: .color(Color.black.opacity(d.alpha * 0.45)))
                            ctx.fill(Path(ellipseIn: CGRect(x: p.x - d.size / 2, y: p.y - d.size / 2, width: d.size, height: d.size)),
                                     with: .color(Color.white.opacity(d.alpha * 0.9)))
                        }
                    }
                    .allowsHitTesting(false)
                }
                if model.visible && onThisScreen {
                    BuddyView(
                        state: model.state,
                        actionCue: model.actionCue,
                        confirming: model.confirm != nil,
                        micLevel: model.micLevel,
                        time: t,
                        clickPhase: model.clickPhase(at: t),
                        burst: model.burstStart.map { t - $0 }
                    )
                    .scaleEffect(pose.scale, anchor: SwoopCursorShape.unitTip)
                    .rotationEffect(.degrees(pose.tilt), anchor: SwoopCursorShape.unitTip)
                    .position(x: center.x + pose.shake, y: center.y)
                    .allowsHitTesting(false)
                    // Pill: centred on the body centre, its centre 22 pt + half height below it.
                    PillContent(model: model, time: t)
                        .background(GeometryReader { g in
                            Color.clear.preference(key: PillFrameKey.self, value: g.frame(in: .named("overlay")))
                        })
                        .frame(width: 600, height: 60)
                        .position(x: center.x, y: center.y + Theme.Buddy.pillGap + 15)
                }
                if onThisScreen, let b = model.bubble, !b.isEmpty, !b.expired(at: t) {
                    let flip = center.x + 24 + 240 > size.width
                    let w: CGFloat = 264, h: CGFloat = 140
                    // Tail tip sits 16 pt from the body centre (bubble edge 24 pt).
                    let x = flip ? center.x - 16 - w / 2 : center.x + 16 + w / 2
                    SpeechBubble(bubble: b, time: t, tailOnLeft: !flip)
                        .frame(width: w, height: h, alignment: flip ? .trailing : .leading)
                        .position(x: x, y: center.y)
                        .allowsHitTesting(false)
                }
            }
        }
        .coordinateSpace(name: "overlay")
        .frame(width: size.width, height: size.height)
        .onPreferenceChange(PillFrameKey.self) { r in
            let hasPill = model.confirm != nil || (model.state != .idle && !model.labelText.isEmpty)
            model.pillRect = (!hasPill || r.isNull || r.isEmpty) ? nil : r.offsetBy(dx: origin.x, dy: origin.y)
        }
        .accessibilityHidden(model.confirm == nil)
    }
}

/// All ink on one screen, drawn in one canvas. Shapes are clipped to their
/// `clip` rects (the target app's windows); labels are not, so a label next
/// to a window edge stays readable.
struct InkLayer: View {
    let inks: [BuddyModel.Ink]
    let origin: CGPoint
    let time: Double

    var body: some View {
        Canvas { ctx, size in
            for ink in inks {
                var c = ctx
                c.opacity = ink.opacity(at: time)
                let r = ink.rect.offsetBy(dx: -origin.x, dy: -origin.y)
                if let clip = ink.clip, ink.shape != "label" {
                    var p = Path()
                    for w in clip { p.addRect(w.offsetBy(dx: -origin.x, dy: -origin.y)) }
                    c.clip(to: p)
                }
                switch ink.shape {
                case "circle":
                    c.stroke(Path(ellipseIn: r), with: .color(ink.color), lineWidth: 3)
                case "highlight":
                    let p = Path(roundedRect: r.insetBy(dx: -3, dy: -3), cornerRadius: 6)
                    c.fill(p, with: .color(ink.color.opacity(0.14)))
                    c.stroke(p, with: .color(ink.color), lineWidth: 2.5)
                case "arrow":
                    guard let e = ink.end else { continue }
                    Self.arrow(&c, from: r.origin, to: CGPoint(x: e.x - origin.x, y: e.y - origin.y), color: ink.color)
                case "label":
                    Self.label(&c, ink.text ?? "", near: r, size: size, color: ink.color)
                case "text":
                    c.draw(c.resolve(Text(ink.text ?? "").font(Theme.Typography.headline).foregroundColor(ink.color)),
                           at: CGPoint(x: r.midX, y: r.midY))
                default:  // rect (inspect)
                    c.stroke(Path(roundedRect: r, cornerRadius: 6), with: .color(ink.color),
                             style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                }
            }
        }
        .allowsHitTesting(false)
    }

    static func arrow(_ c: inout GraphicsContext, from a: CGPoint, to b: CGPoint, color: Color) {
        let angle = atan2(b.y - a.y, b.x - a.x), head: CGFloat = 14
        var line = Path()
        line.move(to: a)
        line.addLine(to: CGPoint(x: b.x - cos(angle) * head * 0.6, y: b.y - sin(angle) * head * 0.6))
        c.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        var tip = Path()
        tip.move(to: b)
        tip.addLine(to: CGPoint(x: b.x - cos(angle - .pi / 7) * head, y: b.y - sin(angle - .pi / 7) * head))
        tip.addLine(to: CGPoint(x: b.x - cos(angle + .pi / 7) * head, y: b.y - sin(angle + .pi / 7) * head))
        tip.closeSubpath()
        c.fill(tip, with: .color(color))
    }

    /// A bubble below the target (above it near the bottom edge), kept on screen.
    static func label(_ c: inout GraphicsContext, _ text: String, near r: CGRect, size: CGSize, color: Color) {
        guard !text.isEmpty else { return }
        let t = c.resolve(Text(text).font(Theme.Typography.headline).foregroundColor(.white))
        let m = t.measure(in: CGSize(width: 280, height: 60))
        let w = m.width + 20, h = m.height + 10
        let below = r.maxY + 10 + h < size.height
        let x = min(max(8, r.midX - w / 2), size.width - w - 8)
        let y = below ? r.maxY + 10 : r.minY - 10 - h
        let box = CGRect(x: x, y: y, width: w, height: h)
        c.fill(Path(roundedRect: box, cornerRadius: h / 2), with: .color(color))
        c.draw(t, in: box.insetBy(dx: 10, dy: 5))
    }
}

/// Confirmation pill when a confirm is pending, else the label pill.
struct PillContent: View {
    @ObservedObject var model: BuddyModel
    let time: Double
    var body: some View {
        Group {
            if let c = model.confirm {
                ConfirmPill(summary: c.summary, remaining: c.remaining(at: time), total: c.total, hovering: c.hoverStart != nil,
                            onApprove: { model.answerConfirm(true) }, onCancel: { model.answerConfirm(false) })
                    .onHover { model.hoverConfirm($0) }
            } else if model.state != .idle && !model.labelText.isEmpty {
                LabelPill(state: model.state, text: model.labelText, time: time, onStop: { model.onStop?() })
            }
        }
        .animation(Theme.Motion.snappy, value: model.state)
    }
}

/// Owns the overlay windows, stepping animations at 60 Hz only when needed
/// and driving idle cursor-following at a low rate from pointer-move events.
public final class OverlayController {
    public static let followHz: Double = 10

    public let model: BuddyModel
    /// The drawing layer: shapes, ink and the answer card (DrawOverlay.swift).
    public let drawing = DrawOverlayController()
    var panels: [OverlayPanel] = []
    var timer: Timer?
    var followTimer: Timer?
    var observer: NSObjectProtocol?
    var globalMouseMonitor: Any?
    var localMouseMonitor: Any?
    var shown = false
    var stepping = false
    var lastFollowDispatch: Double = 0
    var pointerProvider: () -> CGPoint = { Displays.pointer }

    public var isTimerRunning: Bool { timer != nil }
    public var isFollowTimerRunning: Bool { followTimer != nil }
    public var shouldShowPanels: Bool { shown && model.hasVisibleContent }
    public var hasVisiblePanels: Bool { panels.contains(where: \.isVisible) }

    public init(model: BuddyModel = BuddyModel()) {
        self.model = model
        self.model.onNeedStep = { [weak self] in self?.ensureTimerIfNeeded() }
        self.model.onNeedFollow = { [weak self] in self?.ensureFollowIfNeeded() }
        self.drawing.store.onNeedStep = { [weak self] in self?.ensureTimerIfNeeded() }
    }

    deinit {
        stopTimer()
        stopFollowTimer()
        removeMouseMonitors()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    public func show() {
        shown = true
        drawing.show()
        rebuild()
        stopTimer()
        stopFollowTimer()
        installMouseMonitors()
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.drawing.rebuild()
                self?.rebuild()
            }
        }
        ensureTimerIfNeeded()
    }

    public func hide() {
        shown = false
        stopTimer()
        stopFollowTimer()
        removeMouseMonitors()
        for p in panels {
            p.orderOut(nil)
            if !p.ignoresMouseEvents { p.ignoresMouseEvents = true }
            OwnWindows.set(p.windowNumber, ignoresMouseEvents: true)
        }
        model.pillRect = nil
        OwnWindows.setTakingClicks([])
        drawing.hide()
    }

    func syncVisibility() {
        let visible = shouldShowPanels
        for p in panels {
            if visible {
                if !p.isVisible {
                    p.orderFrontRegardless()
                    OwnWindows.set(p.windowNumber, ignoresMouseEvents: p.ignoresMouseEvents)
                }
            } else {
                if p.isVisible { p.orderOut(nil) }
                if !p.ignoresMouseEvents { p.ignoresMouseEvents = true }
                OwnWindows.set(p.windowNumber, ignoresMouseEvents: true)
            }
        }
        if !visible {
            model.pillRect = nil
            OwnWindows.setTakingClicks([])
        }
    }

    func ensureTimerIfNeeded() {
        guard shown else { return }
        syncVisibility()
        drawing.syncVisibility()
        if model.isAnimating || drawing.isAnimating {
            stopFollowTimer()
            guard timer == nil else { return }
            let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.step() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !stepping {
            step()
        }
    }

    func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    func ensureFollowIfNeeded() {
        guard shown else { return }
        if !model.canFollowPointer() {
            stopFollowTimer()
            return
        }
        guard timer == nil, !model.isAnimating, !drawing.isAnimating else { return }
        if !model.cursorSettled, followTimer == nil {
            let t = Timer(timeInterval: 1.0 / Self.followHz, repeats: true) { [weak self] _ in self?.followStep() }
            RunLoop.main.add(t, forMode: .common)
            followTimer = t
        }
    }

    func stopFollowTimer() {
        followTimer?.invalidate()
        followTimer = nil
    }

    func installMouseMonitors() {
        guard globalMouseMonitor == nil, localMouseMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            self?.onPointerMoved()
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.onPointerMoved()
            return event
        }
    }

    func removeMouseMonitors() {
        if let m = globalMouseMonitor {
            NSEvent.removeMonitor(m)
            globalMouseMonitor = nil
        }
        if let m = localMouseMonitor {
            NSEvent.removeMonitor(m)
            localMouseMonitor = nil
        }
    }

    func onPointerMoved() {
        guard shown, timer == nil, !model.isAnimating, !drawing.isAnimating, model.canFollowPointer() else { return }
        model.cursorSettled = false
        let now = BuddyModel.now
        if now - lastFollowDispatch >= 1.0 / Self.followHz {
            lastFollowDispatch = now
            followStep()
        }
        ensureFollowIfNeeded()
    }

    func followStep() {
        guard shown, timer == nil, !model.isAnimating, !drawing.isAnimating, model.canFollowPointer() else {
            stopFollowTimer()
            return
        }
        let pointer = pointerProvider()
        model.followStep(pointer: pointer)
        updatePillHitTesting(pointer: pointer)
        if model.cursorSettled {
            stopFollowTimer()
        }
    }

    func setActiveForTesting(_ on: Bool) {
        shown = on
        drawing.shown = on
        if on {
            ensureTimerIfNeeded()
            ensureFollowIfNeeded()
        } else {
            stopTimer()
            stopFollowTimer()
        }
    }

    func updatePillHitTesting(pointer: CGPoint) {
        let pill = shouldShowPanels ? model.pillRect?.insetBy(dx: -2, dy: -2) : nil
        OwnWindows.setTakingClicks(pill.map { [$0] } ?? [])
        let overPill = pill?.contains(pointer) ?? false
        for p in panels where p.ignoresMouseEvents == overPill {
            p.ignoresMouseEvents = !overPill
        }
    }

    /// Let the model see Swoopdrop: include the overlay in screen capture.
    public func setVisibleToCapture(_ on: Bool) {
        visibleToCapture = on
        panels.forEach { $0.sharingType = on ? .readOnly : .none }
    }

    /// True when the user lets the model see Swoopdrop: then anything on the
    /// pill can reach the model through a frame.
    public private(set) var visibleToCapture = false

    /// Window numbers to exclude from capture by id (belt and braces).
    public var windowNumbers: [Int] { panels.map(\.windowNumber) }

    func rebuild() {
        for p in panels {
            p.orderOut(nil)
            OwnWindows.set(p.windowNumber, ignoresMouseEvents: false)  // the number may go to another window of ours
        }
        panels = NSScreen.screens.map { screen in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            let p = OverlayPanel(screen: screen, displayID: id)
            let b = CGDisplayBounds(id)
            let host = NSHostingView(rootView: OverlayRootView(model: model, origin: b.origin, size: b.size))
            p.contentView = host
            OwnWindows.set(p.windowNumber, ignoresMouseEvents: p.ignoresMouseEvents)
            return p
        }
        syncVisibility()
    }

    func step() {
        stepping = true
        defer { stepping = false }
        let pointer = pointerProvider()
        model.advance(pointer: pointer)
        drawing.step(pointer: pointer, now: model.clockTime)
        syncVisibility()
        updatePillHitTesting(pointer: pointer)
        if !model.isAnimating && !drawing.isAnimating {
            stopTimer()
            ensureFollowIfNeeded()
        }
    }
}
