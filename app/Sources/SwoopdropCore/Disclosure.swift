import Foundation

/// What Swoopdrop tells people about the data it sends, and to whom. Pure, so
/// the wording is tested and the same in onboarding, the popover and the
/// menu bar.
public enum Disclosure {
    /// True for localhost and loopback addresses (127.0.0.0/8, ::1), the same
    /// rule the brain uses; any other name may resolve off this Mac.
    public static func isLoopback(host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" || h == "::1" || h == "0:0:0:0:0:0:0:1" { return true }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { UInt8($0) != nil }
    }

    /// The host receiving data for a configured base URL, or nil when it stays
    /// on this Mac (empty defaults to localhost, or any loopback address).
    public static func endpointRecipient(baseURL: String?) -> String? {
        let raw = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let target = raw.isEmpty ? BrainLaunch.defaultBaseURL : raw
        guard let host = URL(string: target)?.host, !host.isEmpty else { return target }
        return isLoopback(host: host) ? nil : host
    }

    /// Recipient label used when planning via the Antigravity CLI (`agy`).
    public static let agyRecipient = "Google (Antigravity CLI)"
    /// Recipient label used when planning via OpenCode's free models.
    public static let opencodeRecipient = "OpenCode Zen (free models)"

    /// Who receives data while Swoopdrop runs: Google when using the
    /// Antigravity CLI, OpenCode Zen when using OpenCode, or the configured
    /// endpoint when remote (not in Demo mode).
    public static func recipients(
        baseURL: String = BrainLaunch.defaultBaseURL,
        demo: Bool = false,
        agy: Bool = false,
        opencode: Bool = false
    ) -> [String] {
        guard !demo else { return [] }
        if agy { return [agyRecipient] }
        if opencode { return [opencodeRecipient] }
        guard let host = endpointRecipient(baseURL: baseURL) else { return [] }
        return [host]
    }

    /// "Server A", "Server A and Server B", "A, B and C".
    public static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }

    /// The first-run screen, shown once before any frame is sent. Speech becomes
    /// text on this Mac via Apple Speech and audio is never sent.
    /// With memory on (the default) it also says what memory sends.
    public static func firstRun(recipients: [String], memoryOn: Bool = false) -> String {
        guard !recipients.isEmpty else {
            let base = "Swoopdrop reads your screen, your voice and the text of the app you are using on this Mac only, while it is running."
            return memoryOn ? base + " " + memoryLocal : base
        }
        let base = "Swoopdrop sends your screen and the text of the app you are using to \(list(recipients)), while it is running. Your voice stays on this Mac."
        return memoryOn ? base + " " + memorySent : base
    }

    static let voiceStays = "; your voice stays on this Mac"

    /// Memory (Settings > Privacy), when the model is remote.
    public static let memorySent = "Memory is on: your requests also carry a short list of your recent tasks and stated preferences, kept only on this Mac in ~/.swoopdrop."
    /// Memory with a model on this Mac: nothing leaves it.
    public static let memoryLocal = "Memory is on: your recent tasks and stated preferences stay on this Mac in ~/.swoopdrop."

    /// The first-run screen for the current setup.
    public static func firstRun(baseURL: String, demo: Bool = false, agy: Bool = false, opencode: Bool = false, memoryOn: Bool = false) -> String {
        firstRun(recipients: recipients(baseURL: baseURL, demo: demo, agy: agy, opencode: opencode), memoryOn: memoryOn)
    }

    /// What the user agreed to: the set of hosts named in the disclosure
    /// they accepted (nil before the first acceptance).
    public struct Consent: Equatable, Sendable {
        public private(set) var accepted: Set<String>?

        public init(accepted: Set<String>? = nil) { self.accepted = accepted }

        /// Recipients not accepted yet (all of them before first acceptance), in the order given.
        public func unaccepted(_ recipients: [String]) -> [String] {
            recipients.filter { !(accepted ?? []).contains($0) }
        }

        /// True when the disclosure was accepted once and covers everyone in `recipients`.
        public func covers(_ recipients: [String]) -> Bool {
            accepted != nil && unaccepted(recipients).isEmpty
        }

        /// "I understand": the accepted set grows to include `recipients`.
        public mutating func accept(_ recipients: [String]) {
            accepted = (accepted ?? []).union(recipients)
        }

        /// The stored form (sorted names), nil before the first acceptance.
        public var stored: [String]? { accepted.map { $0.sorted() } }

        public static func load(stored: [String]?, legacyAccepted: Bool, legacyRecipients: () -> [String]) -> Consent {
            if let stored { return Consent(accepted: Set(stored)) }
            return legacyAccepted ? Consent(accepted: Set(legacyRecipients())) : Consent()
        }
    }

    /// The extra line when the disclosure is shown again: who is new.
    public static func newRecipientsLine(_ new: [String]) -> String? {
        new.isEmpty ? nil : "New since you last agreed: \(list(new))."
    }

    /// The line under it, next to the Private mode link.
    public static let privateModeHint = "Private mode sends only the windows of one app you pick."

    public static func menuBarTitle(capture: CaptureMode, targetApp: String?, recipients: [String], active: Bool = true) -> String {
        let app = targetApp.flatMap { $0.isEmpty ? nil : $0 }
        if capture == .app && app == nil { return "Private: no app picked" }
        if recipients.isEmpty { return "Stays on this Mac" }
        guard active else { return "Shared with \(list(recipients)) when you ask" }
        return "\(capture == .screen ? "Screen" : app ?? "") → \(recipients.joined(separator: ", "))"
    }

    public static func indicator(capture: CaptureMode, targetApp: String?, recipients: [String], active: Bool = true) -> String {
        switch capture {
        case .screen:
            if recipients.isEmpty { return "Your screen, voice and app text stay on this Mac" }
            return active ? "Sending your screen and app text to \(list(recipients))\(voiceStays)"
                : "Shared with \(list(recipients)) when you ask: your screen and app text\(voiceStays)"
        case .app:
            guard let app = targetApp, !app.isEmpty else { return "Private mode: pick an app to share in Settings" }
            if recipients.isEmpty { return "Private: only \(app), and it stays on this Mac" }
            return active ? "Private: sending only \(app) to \(list(recipients))\(voiceStays)"
                : "Private: \(app) only, shared with \(list(recipients)) when you ask\(voiceStays)"
        }
    }
}
