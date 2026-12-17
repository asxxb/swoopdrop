import SwiftUI
import SwoopdropCore

enum ProviderState { case notSetUp, ready, inUse }

/// One collapsible row in the provider list. The setup view goes in `content`.
struct ProviderRow<Content: View>: View {
    let option: ProviderOption
    let state: ProviderState
    /// Overrides the option's own recipient (the endpoint's depends on the base URL).
    var recipient: String? = nil
    let expanded: Bool
    let onTap: () -> Void
    @ViewBuilder var content: () -> Content

    private var dataText: String? {
        guard option.isSelectable else { return nil }
        if let r = recipient ?? option.dataRecipient { return "Sent to \(r)" }
        return nil
    }

    private var dotColor: Color {
        switch state {
        case .inUse: return .green
        case .ready: return .yellow
        case .notSetUp: return .gray.opacity(0.5)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    Image(systemName: option.symbol)
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .foregroundStyle(OB.ink)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(option.name).font(.system(.headline, weight: .bold)).foregroundStyle(OB.ink)
                            if option.isFree { badge("Free", tint: .green) }
                            if !option.isSelectable { badge("Coming soon", tint: .gray) }
                        }
                        Text(option.tagline).font(.callout).foregroundStyle(OB.ink2)
                    }
                    Spacer(minLength: 0)
                    if let dataText { badge(dataText, tint: .blue) }
                    if option.isSelectable {
                        Circle().fill(dotColor).frame(width: 9, height: 9)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(OB.ink2)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!option.isSelectable)
            .obControl(option.name, hint: option.isSelectable ? "Shows the setup for \(option.name)" : "Not available yet")

            if expanded && option.isSelectable {
                content()
                    .padding(.top, 2)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12)
            .fill(Color.primary.opacity(state == .inUse ? 0.10 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(state == .inUse ? Color.green.opacity(0.6) : Color.primary.opacity(0.15)))
        .opacity(option.isSelectable ? 1 : 0.55)
    }

    private func badge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.18)))
            .foregroundStyle(tint == .gray ? OB.ink2 : tint)
    }
}
