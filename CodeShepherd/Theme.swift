import SwiftUI

enum Theme {
    static let accent = Color(red: 0.08, green: 0.33, blue: 0.46)
    static let disclosureHeaderPadding: CGFloat = 3
    @MainActor static let disclosureGroup = FullWidthDisclosureGroupStyle()
    @MainActor static let timelineDisclosureGroup = FullWidthDisclosureGroupStyle(indentsContent: false, animatesExpansion: false)

    enum SessionSelection {
        static let tint = Color(nsColor: .controlAccentColor)
        static let fill = tint.opacity(0.23)
        static let border = tint.opacity(0.55)
    }

    enum AgentConfiguration {
        static let contentWidth: CGFloat = 920
        static let contentInset: CGFloat = 28
        static let sectionSpacing: CGFloat = 22

        enum Claude {
            static let widthFraction: CGFloat = 0.42
            static let contentWidth = AgentConfiguration.contentWidth * widthFraction
            static let sectionSpacing: CGFloat = 16
            static let cardInset: CGFloat = 12
            static let cardSpacing: CGFloat = 9
            static let rowSpacing: CGFloat = 7
            static let summarySpacing: CGFloat = 5
            static let actionSpacing: CGFloat = 8
            static let controlSize: ControlSize = .small
        }
    }

    enum NewSession {
        static let width: CGFloat = 608
        static let inset: CGFloat = 24
        static let sectionSpacing: CGFloat = 16
        static let controlSpacing: CGFloat = 10
        static let labelSpacing: CGFloat = 5
        static let editorHeight: CGFloat = 136
    }

    enum Projects {
        static let inset: CGFloat = 24
        static let sectionSpacing: CGFloat = 16
        static let cardMinimumWidth: CGFloat = 390
        static let cardMinimumHeight: CGFloat = 166
        static let cardSpacing: CGFloat = 14
        static let footerHeight: CGFloat = 38
        static let cardInset: CGFloat = 16
        static let cardRadius: CGFloat = 12
        static let iconSize: CGFloat = 36
        static let iconRadius: CGFloat = 9
        static let badgeInset: CGFloat = 8
        static let labelSpacing: CGFloat = 4
    }

    enum SlashCompletion {
        static let commandColor = NSColor.systemTeal
        static let rowHeight: CGFloat = 38
        static let menuHeight: CGFloat = 210
        static let menuInset: CGFloat = 4
        static let rowInset: CGFloat = 8
        static let rowSpacing: CGFloat = 2
        static let radius: CGFloat = 7
        static let editorLineHeight: CGFloat = 23
        static let gap: CGFloat = 5
    }

    enum StopIndicator {
        static let diameter: CGFloat = 18
        static let glyphSize: CGFloat = 9
        static let lineWidth: CGFloat = 1
        static let tint = Color.green
        static let dimOpacity = 0.4
        static let staticOpacity = 0.8
        static let halfCycle: TimeInterval = 1.1
    }

    enum Insight {
        static let cardInset: CGFloat = 14
        static let cardRadius: CGFloat = 9
        static let cardOpacity = 0.28
        static let sectionSpacing: CGFloat = 12
        static let rowSpacing: CGFloat = 8
        static let titleSpacing: CGFloat = 4
        static let barHeight: CGFloat = 7
        static let minimumBarWidth: CGFloat = 2
        static let timingBarHeight: CGFloat = 12
        static let timingHoverWidth: CGFloat = 260
        static let timingHoverRadius: CGFloat = 4
        static let workflowHoverClearance: CGFloat = 64
        static let timingValueWidth: CGFloat = 78
        static let timingShareWidth: CGFloat = 60
        static let timingMarkerSize: CGFloat = 7
        static let timingSeparatorInset: CGFloat = 20
        static let sessionChartHeight: CGFloat = 224
        static let subagentLabelWidth: CGFloat = 122
        static let subagentStatusWidth: CGFloat = 108
        static let subagentAxisHeight: CGFloat = 20
        static let subagentTurnTint = WorkflowPalette.color(0xA88AE1)
        static let timingOverlapTint = Color.purple
        static let timingOverlapOpacity = 0.15
        static let timingGapTint = Color.secondary.opacity(0.45)
        static let evidenceInset: CGFloat = 18
        static let evidenceWidth: CGFloat = 520
        static let evidenceHeight: CGFloat = 365
    }

    enum Conversation {
        static let composerInset: CGFloat = 7
        static let composerRadius: CGFloat = 8
        static let placeholderInset = EdgeInsets(top: 1, leading: 5, bottom: 0, trailing: 0)
    }

    enum LiveActivity {
        static let rowHeight: CGFloat = 16
        static let rowSpacing: CGFloat = 4
        static let columnSpacing: CGFloat = 9
        static let actionInset: CGFloat = 6
        static let controlHeight: CGFloat = 22
    }

    enum Inspector {
        static let pageSpacing: CGFloat = 15
        static let pagePadding: CGFloat = 16
        static let titleFont: Font = .title2.weight(.semibold)
        static let sectionFont: Font = .headline
        static let bodyFont: Font = .callout
        static let listSpacing: CGFloat = 5
        static let rowPadding: CGFloat = 8
        static let rowRadius: CGFloat = 6
        static let rowOpacity = 0.42
        static let cardPadding: CGFloat = 11
        static let cardRadius: CGFloat = 9
        static let cardOpacity = 0.45
        static let iconSize: CGFloat = 34
        static let iconRadius: CGFloat = 8
        static let iconTintOpacity = 0.15
        static let badgeFont: Font = .caption.weight(.semibold)
        static let badgeHorizontalPadding: CGFloat = 8
        static let badgeVerticalPadding: CGFloat = 4
        static let badgeOpacity = 0.12
    }
}

struct FullWidthDisclosureGroupStyle: DisclosureGroupStyle {
    var indentsContent = true
    var animatesExpansion = true
    private let indicatorWidth: CGFloat = 12
    private let spacing: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(animatesExpansion ? .default : nil) { configuration.isExpanded.toggle() }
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
                .padding(.vertical, Theme.disclosureHeaderPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sessionControlHover()
            .accessibilityValue(configuration.isExpanded ? Text("Expanded") : Text("Collapsed"))

            if configuration.isExpanded {
                configuration.content
                    .padding(.leading, indentsContent ? indicatorWidth + spacing : 0)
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
