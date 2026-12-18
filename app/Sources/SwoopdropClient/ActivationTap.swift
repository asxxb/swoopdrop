import CoreGraphics
import Foundation
import SwoopdropCore

/// App-level, listen-only tap for the double-tap wake gesture. It exists whenever the
/// gesture is switched on, with or without a session, and never modifies or blocks events.
/// Needs Accessibility or Input Monitoring; `start()` returns false when the system refuses.
public final class ActivationTap {
    /// Two quick, clean taps of the chosen modifier.
    public var onDoubleTap: (() -> Void)?
    public private(set) var error: String?

    public var modifier: DoubleTapModifier {
        get { detector.modifier }
        set { detector.modifier = newValue; detector.reset() }
    }

    private let detector: DoubleTapDetector
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    public init(modifier: DoubleTapModifier = .control) {
        detector = DoubleTapDetector(modifier: modifier)
    }

    static let mask: CGEventMask = {
        let types: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        return types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
    }()

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        guard let observed = UserInputTap.observe(type, event, time: now), !observed.isOurs else { return }
        if type == .flagsChanged {
            if detector.feed(ModifierSnapshot(event.flags), at: now) { onDoubleTap?() }
        } else {
            detector.otherInput()
        }
    }

    @discardableResult
    public func start() -> Bool {
        guard tap == nil else { return true }
        let ref = Unmanaged.passUnretained(self).toOpaque()
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<ActivationTap>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }
            } else {
                me.handle(type, event)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                        eventsOfInterest: Self.mask, callback: cb, userInfo: ref)
        else {
            error = "cannot create the input tap (grant Accessibility or Input Monitoring)"
            return false
        }
        error = nil
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    public func stop() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil
        source = nil
        detector.reset()
    }
}
