import SwiftUI

enum Theme {
    static let accent = Color(red: 0.08, green: 0.33, blue: 0.46)
    @MainActor static let disclosureGroup = FullWidthDisclosureGroupStyle()
}

struct FullWidthDisclosureGroupStyle: DisclosureGroupStyle {
    private let indicatorWidth: CGFloat = 12
    private let spacing: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation { configuration.isExpanded.toggle() }
            } label: {
                HStack(spacing: spacing) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: indicatorWidth)
                        .accessibilityHidden(true)
                    configuration.label
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sessionControlHover()
            .accessibilityValue(configuration.isExpanded ? Text("Expanded") : Text("Collapsed"))

            if configuration.isExpanded {
                configuration.content
                    .padding(.leading, indicatorWidth + spacing)
            }
        }
    }
}

extension View {
    func sessionControlHover() -> some View { modifier(SessionControlHover()) }
}

private struct SessionControlHover: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if enabled && hovered {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(.primary.opacity(0.14))
                        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.22)) }
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onHover { hovered = $0 }
    }
}
