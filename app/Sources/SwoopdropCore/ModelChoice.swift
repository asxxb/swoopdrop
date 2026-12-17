import Foundation

/// Pure logic for "is the selected model able to do real work, and if not,
/// what do we tell the user and what do we offer". Demo mode plans and never
/// acts; a remote endpoint with no Keychain key also prompts for Settings.
public enum ModelChoice {
    /// Shown wherever Demo mode is active.
    public static let demoNotice =
        "Demo mode is on. It is a scripted demo: it shows a plan and where it would act, but it never clicks or types. Use your configured model to get work done."

    /// What the popover offers when the selected model cannot do real work.
    public struct Offer: Equatable, Sendable {
        /// True when one click can leave Demo mode for the configured endpoint.
        public var canSwitchToConfigured: Bool
        /// The button.
        public var title: String
        /// One plain sentence above the button.
        public var note: String
        public init(canSwitchToConfigured: Bool = false, title: String, note: String) {
            self.canSwitchToConfigured = canSwitchToConfigured
            self.title = title
            self.note = note
        }
    }

    /// True when the active configuration cannot act: Demo mode, or a remote
    /// endpoint whose API key is not saved in the Keychain (AGY and OpenCode need no key).
    public static func needsRealModel(demo: Bool, agy: Bool = false, opencode: Bool = false, baseURL: String, keySaved: (String) -> Bool) -> Bool {
        if demo { return true }
        if agy || opencode { return false }
        if Disclosure.endpointRecipient(baseURL: baseURL) != nil { return !keySaved(BrainLaunch.apiKeyAccount) }
        return false
    }

    /// The offer when the active model cannot act, nil when ready.
    public static func offer(demo: Bool, agy: Bool = false, opencode: Bool = false, baseURL: String, keySaved: (String) -> Bool) -> Offer? {
        guard needsRealModel(demo: demo, agy: agy, opencode: opencode, baseURL: baseURL, keySaved: keySaved) else { return nil }
        let remoteHost = Disclosure.endpointRecipient(baseURL: baseURL)
        let hasKey = keySaved(BrainLaunch.apiKeyAccount)
        if demo {
            if agy || opencode || remoteHost == nil || hasKey {
                return Offer(canSwitchToConfigured: true, title: "Use configured model", note: demoNotice)
            }
            return Offer(canSwitchToConfigured: false, title: "Configure model",
                         note: demoNotice + " Add an API key in Settings > Models or point Base URL at a local server.")
        }
        return Offer(canSwitchToConfigured: false, title: "Open Settings > Models",
                     note: "\(remoteHost ?? "This endpoint") needs an API key before it can work. Paste it in Settings > Models.")
    }
}
