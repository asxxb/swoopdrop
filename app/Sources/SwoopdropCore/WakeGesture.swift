import Foundation

/// How the user wakes Swoopdrop without the hold-to-talk keys.
/// Double-tap needs no microphone until it fires. A spoken wake word will be a separate opt-in.
public enum WakeGesture: String, CaseIterable, Sendable {
    case off
    case doubleControl
    case doubleOption

    public static let `default`: WakeGesture = .doubleControl

    /// The modifier to watch, or nil when the gesture is off.
    public var modifier: DoubleTapModifier? {
        switch self {
        case .off: return nil
        case .doubleControl: return .control
        case .doubleOption: return .option
        }
    }

    public var title: String {
        switch self {
        case .off: return "Off"
        case .doubleControl: return "Double-tap ⌃ Control"
        case .doubleOption: return "Double-tap ⌥ Option"
        }
    }
}
