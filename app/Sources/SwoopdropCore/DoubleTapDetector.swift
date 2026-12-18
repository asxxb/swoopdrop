import Foundation

/// Modifier keys that can be double-tapped to wake Swoopdrop.
/// Control and Option only: Shift and Command are used constantly while typing.
public enum DoubleTapModifier: String, CaseIterable, Sendable {
    case control, option
}

/// Which modifier keys are down right now (from a flagsChanged event).
public struct ModifierSnapshot: Equatable, Sendable {
    public var control: Bool
    public var option: Bool
    public var shift: Bool
    public var command: Bool
    public var function: Bool

    public init(control: Bool = false, option: Bool = false, shift: Bool = false,
                command: Bool = false, function: Bool = false) {
        self.control = control
        self.option = option
        self.shift = shift
        self.command = command
        self.function = function
    }

    func isDown(_ m: DoubleTapModifier) -> Bool {
        switch m {
        case .control: return control
        case .option: return option
        }
    }

    /// Any modifier other than `m` is held: a chord such as ⌃⇧, not a tap.
    func anyDown(except m: DoubleTapModifier) -> Bool {
        (m != .control && control) || (m != .option && option) || shift || command || function
    }
}

/// Recognizes two quick, clean taps of one modifier key (no other key or click
/// between them). It fires on the second release, so a held modifier or a
/// shortcut such as ⌃C never counts.
public final class DoubleTapDetector {
    public var modifier: DoubleTapModifier
    /// A tap is a press shorter than this (seconds).
    public var maxHold: Double = 0.25
    /// Longest gap between the first release and the second press.
    public var maxGap: Double = 0.35

    private enum Phase {
        case idle
        case firstDown(Double)
        case firstUp(Double)
        case secondDown(Double)
    }
    private var phase: Phase = .idle
    private var wasDown = false

    public init(modifier: DoubleTapModifier = .control) {
        self.modifier = modifier
    }

    public func reset() { phase = .idle }

    /// A normal key, a click or a scroll happened: whatever was building up is not a double-tap.
    public func otherInput() { phase = .idle }

    /// Feed every flagsChanged event. True exactly when a double-tap completes.
    public func feed(_ m: ModifierSnapshot, at t: Double) -> Bool {
        let down = m.isDown(modifier)
        defer { wasDown = down }
        if m.anyDown(except: modifier) {
            phase = .idle
            return false
        }
        guard down != wasDown else { return false }
        switch (phase, down) {
        case (.idle, true):
            phase = .firstDown(t)
        case (.firstDown(let start), false):
            phase = (t - start <= maxHold) ? .firstUp(t) : .idle
        case (.firstUp(let released), true):
            phase = (t - released <= maxGap) ? .secondDown(t) : .firstDown(t)
        case (.secondDown(let start), false):
            phase = .idle
            return t - start <= maxHold
        default:
            phase = .idle
        }
        return false
    }
}
