import SwiftUI
import SwoopdropCore
import SwoopdropClient

/// Header for the model step: one pixel-style node per provider in the catalog.
/// The Swoopdrop cursor flies in from the corner, lands on the selected node and
/// stays there; changing the selection flies it to the new node.
struct ProviderConstellation: View {
    let selected: String
    var options: [ProviderOption] = ProviderCatalog.all
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onboardingStatic) private var isStatic
    @State private var arrived = false
    @State private var pulse = false

    private var still: Bool { reduceMotion || isStatic }
    private static let stars: [(CGFloat, CGFloat)] = [
        (0.05, 0.2), (0.12, 0.75), (0.2, 0.35), (0.31, 0.85), (0.4, 0.15), (0.47, 0.7), (0.55, 0.3),
        (0.63, 0.88), (0.72, 0.18), (0.8, 0.6), (0.88, 0.3), (0.94, 0.8), (0.97, 0.12),
    ]

    private func center(_ i: Int, in size: CGSize) -> CGPoint {
        let n = CGFloat(options.count)
        return CGPoint(x: size.width * (CGFloat(i) + 1) / (n + 1),
                       y: size.height * (i % 2 == 0 ? 0.38 : 0.52))
    }

    var body: some View {
        GeometryReader { g in
            let size = g.size
            let centers = options.indices.map { center($0, in: size) }
            let selectedIndex = options.firstIndex { $0.id == selected }
            ZStack {
                // faint stars
                ForEach(Self.stars.indices, id: \.self) { i in
                    Rectangle().fill(OB.heroInk.opacity(0.22))
                        .frame(width: 2, height: 2)
                        .position(x: size.width * Self.stars[i].0, y: size.height * Self.stars[i].1)
                }
                // constellation lines
                Path { p in
                    for (i, c) in centers.enumerated() { i == 0 ? p.move(to: c) : p.addLine(to: c) }
                }
                .stroke(OB.heroInk.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [3, 5]))

                ForEach(options.indices, id: \.self) { i in
                    node(options[i], isSelected: i == selectedIndex).position(centers[i])
                }

                if let si = selectedIndex {
                    let tip = CGPoint(x: centers[si].x + 19, y: centers[si].y + 2)
                    let target = (arrived || still) ? tip : CGPoint(x: -40, y: -40)
                    BuddyView(state: .idle)
                        .scaleEffect(1.4, anchor: SwoopCursorShape.unitTip)
                        .position(SwoopCursorShape.center(forTip: target, width: Theme.Buddy.size))
                        .animation(.spring(response: 0.8, dampingFraction: 0.72), value: arrived)
                        .animation(.spring(response: 0.6, dampingFraction: 0.75), value: selected)
                }
            }
        }
        .onAppear {
            guard !still else { arrived = true; return }
            arrived = true
            withAnimation(.easeOut(duration: 1.5).repeatForever(autoreverses: false)) { pulse = true }
        }
    }

    @ViewBuilder private func node(_ o: ProviderOption, isSelected: Bool) -> some View {
        VStack(spacing: 5) {
            ZStack {
                if isSelected && !still {
                    RoundedRectangle(cornerRadius: 6).stroke(OB.heroInk.opacity(0.5), lineWidth: 1.5)
                        .frame(width: 36, height: 36)
                        .scaleEffect(pulse ? 1.7 : 1).opacity(pulse ? 0 : 0.7)
                }
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.white.opacity(isSelected ? 1 : (o.isSelectable ? 0.6 : 0.25)))
                    .frame(width: 36, height: 36)
                    .overlay(RoundedRectangle(cornerRadius: 6)
                        .stroke(isSelected ? OB.action : Color.clear, lineWidth: 2))
                    .shadow(color: .black.opacity(isSelected ? 0.18 : 0.08), radius: 6, y: 3)
                Image(systemName: o.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(nsColor: NSColor(hex: 0x14161A)).opacity(o.isSelectable ? 1 : 0.45))
            }
            Text(o.name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(OB.heroInk.opacity(isSelected ? 1 : 0.7))
                .lineLimit(1).fixedSize()
        }
    }
}
