import Foundation

/// One way Swoopdrop can plan its steps. The onboarding list is built from these,
/// so adding a provider means adding one entry here plus its setup view.
public struct ProviderOption: Identifiable, Equatable {
    public enum Availability: Equatable { case available, comingSoon }

    public let id: String
    public let name: String
    public let tagline: String
    /// Who receives screenshots; shown on the row's data chip. nil = stays on this Mac.
    public let dataRecipient: String?
    public let symbol: String
    public let isFree: Bool
    public let availability: Availability

    public var isSelectable: Bool { availability == .available }

    public init(id: String, name: String, tagline: String, dataRecipient: String?,
                symbol: String, isFree: Bool = false, availability: Availability = .available) {
        self.id = id
        self.name = name
        self.tagline = tagline
        self.dataRecipient = dataRecipient
        self.symbol = symbol
        self.isFree = isFree
        self.availability = availability
    }
}

public enum ProviderCatalog {
    public static let agy = ProviderOption(
        id: "agy", name: "Antigravity CLI", tagline: "Sign in with Google",
        dataRecipient: "Google", symbol: "sparkles", isFree: true)

    public static let opencode = ProviderOption(
        id: "opencode", name: "OpenCode", tagline: "Free models, no sign-in",
        dataRecipient: "OpenCode Zen", symbol: "chevron.left.forwardslash.chevron.right", isFree: true)

    public static let endpoint = ProviderOption(
        id: "endpoint", name: "Your own endpoint", tagline: "OpenAI-compatible, bring a key",
        dataRecipient: nil, symbol: "link")   // recipient depends on the base URL, filled in by the view

    public static let nextCLI = ProviderOption(
        id: "next-cli", name: "Another CLI", tagline: "Coming soon",
        dataRecipient: nil, symbol: "terminal", isFree: true, availability: .comingSoon)

    public static let demo = ProviderOption(
        id: "demo", name: "Demo model", tagline: "Scripted, never acts",
        dataRecipient: nil, symbol: "play.fill")

    /// Display order: recommended first, demo last.
    public static let all: [ProviderOption] = [agy, opencode, endpoint, nextCLI, demo]
}
