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

    enum SessionAction {
        static let height: CGFloat = 24
        static let radius: CGFloat = 5
        static let inset: CGFloat = 8
        static let statusWidth: CGFloat = 147
        static let spacing: CGFloat = 5
    }

    enum SessionTabs {
        static let surface = Color(nsColor: .textBackgroundColor)
        static let strip = Color(nsColor: NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor.black.withAlphaComponent(dark ? 0.25 : 0.06)
        })
        static let line = Color(nsColor: .separatorColor)
        static let height: CGFloat = 36
        static let topInset: CGFloat = 6
        static let inset: CGFloat = 12
        static let titleWidth: CGFloat = 188
        static let closeSize: CGFloat = 22
        static let radius: CGFloat = 7
    }

    enum Quota {
        // The mark and the first digit also have their own side bearings.
        static let menuBarGap: CGFloat = 5
        static let menuBarMarkOffset: CGFloat = -0.5
        static let menuBarFont = NSFont.monospacedDigitSystemFont(
            ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .medium
        )
        static let buttonWidth: CGFloat = 32
        static let buttonHeight: CGFloat = 31
        static let width: CGFloat = 373
        static let inset: CGFloat = 18
        static let rowGap: CGFloat = 15
        static let windowWidth: CGFloat = 48
        static let valueWidth: CGFloat = 46
        static let barHeight: CGFloat = 4
        static let tint = Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0.64, green: 0.78, blue: 0.73, alpha: 1)
                : NSColor(srgbRed: 0.18, green: 0.48, blue: 0.42, alpha: 1)
        })
    }

    enum Sidebar {
        static let background = Color(nsColor: .windowBackgroundColor)
        static let brandSize: CGFloat = 33
        // The macOS app icon includes transparent space around its visible tile.
        static let brandCanvasSize: CGFloat = 41
        @MainActor static let appIcon: NSImage = {
            // The command-line renderers run from the checkout without an asset catalog.
            if Bundle.main.bundleURL.pathExtension != "app",
               let image = NSImage(contentsOfFile: "CodeShepherd/Assets.xcassets/AppIcon.appiconset/Icon-128.png") {
                return image
            }
            return NSApplication.shared.applicationIconImage
        }()

        static let inset: CGFloat = 11
        static let rowSpacing: CGFloat = 4
        static let groupSpacing = Insight.sectionSpacing
        static let groupHeadingFont: Font = .caption.weight(.medium)
        static let labelSpacing: CGFloat = 9
        static let rowInset: CGFloat = 9
        static let singleLineInset: CGFloat = 7
        static let multilineInset: CGFloat = 8
        static let rowRadius: CGFloat = 7
        static let iconWidth: CGFloat = 20
        static let iconSize: CGFloat = 13
        static let activeIconSize: CGFloat = 8
        static let stackedIconSpacing: CGFloat = 4
        static let evaluationIconSize: CGFloat = 13
        static let evaluationUnreadSize: CGFloat = 6
        static let evaluationRunningTint = Color(nsColor: .systemPurple)
        static let evaluationUnreadTint = Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 1, green: 0.76, blue: 0.36, alpha: 1)
                : NSColor(srgbRed: 0.60, green: 0.33, blue: 0.02, alpha: 1)
        })
        static let selectionOpacity = 0.15

        static func titleFont(selected: Bool) -> Font {
            .system(size: iconSize, weight: selected ? .semibold : .regular)
        }
    }

    enum AgentConfiguration {
        static let contentWidth: CGFloat = 920
        static let contentInset: CGFloat = 28
        static let sectionSpacing: CGFloat = 22
        static let platformCardMinimumWidth: CGFloat = 300
        static let platformCardSpacing = Projects.sectionSpacing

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

    enum Settings {
        static let sidebarWidth: CGFloat = 208
        static let minimumWidth: CGFloat = 900
        static let minimumHeight: CGFloat = 600
        static let contentInset = Projects.inset
        static let detailWidth = AgentConfiguration.contentWidth
        static let sectionSpacing = Projects.sectionSpacing
        static let rowSpacing = Insight.rowSpacing
        static let cardInset = Projects.cardInset
        static let cardRadius = Projects.cardRadius
        static let fieldLabelWidth: CGFloat = 108
        static let minutesFieldWidth: CGFloat = 52
        static let profileInstructionLines = 3...6
        static let profileSpacing = Sidebar.groupSpacing
        static let connectionEditorWidth = NewSession.width
    }

    enum StatusPanel {
        static let width = Quota.width
        static let inset = Quota.inset
        static let rowSpacing = Insight.sectionSpacing
        static let readingsHeight: CGFloat = 330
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

    enum Subtab {
        static let horizontalInset = Inspector.pagePadding
        static let spacing: CGFloat = 13
        static let labelSize: CGFloat = 14
        static let underlineSpacing: CGFloat = 9
        static let underlineHeight: CGFloat = 2
    }

    enum Runs {
        static let contentInset = Projects.inset
        static let contentSpacing = Projects.sectionSpacing
        static let rowSpacing = Insight.titleSpacing
        static let listMinimumWidth: CGFloat = 218
        static let listIdealWidth: CGFloat = 248
        static let listMaximumWidth: CGFloat = 335
        static let detailMinimumWidth: CGFloat = 420
        static let detailMaximumWidth: CGFloat = 740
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

    enum Evaluation {
        static let spacing = Insight.sectionSpacing
        static let labelSpacing = Insight.titleSpacing
        static let rowSpacing = Insight.rowSpacing
        static let pageInset = spacing + labelSpacing
        static let cardInset = spacing
        static let rowInset = rowSpacing
        static let cardRadius = Insight.cardRadius
        static let rowRadius = Inspector.rowRadius
        static let cardOpacity = Insight.cardOpacity
        static let emphasisOpacity = Inspector.badgeOpacity
        static let alternateRowOpacity = emphasisOpacity / 4

        static let intentMinimumWidth: CGFloat = 240
        static let railMinimumWidth: CGFloat = 220
        static let criterionMinimumWidth: CGFloat = 160
        static let attemptMinimumWidth: CGFloat = 88
        static let intentShare: CGFloat = 0.22
        static let railShare: CGFloat = 0.18
        static let criterionShare: CGFloat = 0.44
        static let matrixShare: CGFloat = 1 - intentShare - railShare
        static let wideLayoutScale: CGFloat = 1.5
        static let rowHeight = spacing * 3
        static let chartSize = attemptMinimumWidth
        static let chartRingShare: CGFloat = 0.74
        static let iconWidth = labelSpacing * 4
        static let chipInset = labelSpacing * 1.5
        static let sourcePreviewLines = 3
        static let sourceRowHeight = rowHeight * CGFloat(sourcePreviewLines)
        static let criterionPreviewLines = 2
        static let disclosureHitHeight = rowHeight - rowInset
        static let resourceBarHeight = Insight.barHeight
        static let requestTint = Color.blue
        static let generatorTint = Color.cyan
        static let flowStepHeight = disclosureHitHeight - labelSpacing
        static let flowConnectorWidth = iconWidth
        static let flowStrokeWidth = StopIndicator.lineWidth
        static let sheetWidth = dashboardMaximumWidth / 2
        static let sheetHeight = sheetWidth * (intentShare + matrixShare)
        @MainActor static let disclosure = FullWidthDisclosureGroupStyle(minimumHeaderHeight: disclosureHitHeight)

        static func minimumDashboardWidth(attempts: Int) -> CGFloat {
            let matrixWidth = criterionMinimumWidth + CGFloat(attempts) * attemptMinimumWidth
                + 2 * cardInset
            return intentMinimumWidth + matrixWidth + railMinimumWidth + 2 * spacing
        }

        static let dashboardMinimumWidth = minimumDashboardWidth(attempts: SessionEvaluation.attemptLimit)
        static let dashboardMaximumWidth = dashboardMinimumWidth * wideLayoutScale
        static let taskPickerWidth = dashboardMaximumWidth * (intentShare + railShare)

        static func pass(in scheme: ColorScheme) -> Color {
            WorkflowPalette.color(scheme == .dark ? 0x76C791 : 0x217644)
        }

        static func fail(in scheme: ColorScheme) -> Color {
            WorkflowPalette.color(scheme == .dark ? 0xF09A91 : 0xAD362E)
        }

        static func unknown(in scheme: ColorScheme) -> Color {
            WorkflowPalette.color(scheme == .dark ? 0xE9B465 : 0x89540A)
        }
    }

    enum Conversation {
        static let composerInset: CGFloat = 7
        static let composerRadius: CGFloat = 8
        static let composerHeight: CGFloat = 36
        static let composerGap: CGFloat = 16
        static let placeholderInset = EdgeInsets(top: 1, leading: 5, bottom: 0, trailing: 0)
    }

    enum LiveActivity {
        static let menuWidth: CGFloat = 237
        static let menuRowHeight: CGFloat = 25
        // The timestamp and event icon share one gutter across all feed rows.
        static let blockRadius: CGFloat = 6
        static let sourceWidth: CGFloat = 100
        static let markerWidth: CGFloat = 34
        static let messageSpacing: CGFloat = 12
        static let messageHeading: CGFloat = 21
        static let codeSize: CGFloat = 13

        static func accent(_ scheme: ColorScheme) -> Color {
            WorkflowPalette.color(scheme == .dark ? 0xA5B8FF : 0x344D99)
        }

        static func literal(_ scheme: ColorScheme) -> Color {
            WorkflowPalette.color(scheme == .dark ? 0x87D8CC : 0x00665D)
        }

        static func keyword(_ scheme: ColorScheme) -> Color {
            WorkflowPalette.color(scheme == .dark ? 0xF1A7CC : 0x9A285E)
        }

        static let timestampWidth: CGFloat = 70
        static let readingLineSpacing: CGFloat = 4
        static let readingSize: CGFloat = 15
        static let readingFont = Font.system(size: readingSize, weight: .regular)
        static let operationFont = Font.system(size: 13, weight: .regular)
        static let sourceFont = Font.system(size: 13, weight: .regular)
        static let commandFont = Font.system(size: codeSize, weight: .regular, design: .monospaced)
        static let readingInset = inset + timestampWidth + markerWidth + columnSpacing
        static let heading = Font.system(size: 14, weight: .medium)
        static let metadata = Font.system(size: 12)
        static let bodySize: CGFloat = 15
        static let body = Font.system(size: bodySize)
        static let code = Font.system(size: 13, design: .monospaced)
        static let inset: CGFloat = 16
        static let header: CGFloat = 36
        static let optionHeight: CGFloat = 36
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

struct SettingsFieldRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: Theme.Settings.rowSpacing) {
            Text(title)
                .frame(width: Theme.Settings.fieldLabelWidth, alignment: .leading)
                .accessibilityHidden(true)
            content()
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension View {
    func errorAlert(_ title: LocalizedStringKey, error: Binding<String?>,
                    enabled: @escaping () -> Bool = { true }) -> some View {
        alert(title, isPresented: Binding(
            get: { enabled() && error.wrappedValue != nil },
            set: { if !$0 { error.wrappedValue = nil } }
        )) {
            Button("OK") { error.wrappedValue = nil }
        } message: {
            Text(error.wrappedValue ?? "")
        }
    }

    func settingsCard() -> some View {
        padding(Theme.Settings.cardInset)
            .background(.quaternary.opacity(Theme.Insight.cardOpacity),
                        in: RoundedRectangle(cornerRadius: Theme.Settings.cardRadius))
    }
}

struct SidebarRow<Content: View>: View {
    let icon: String
    let selected: Bool
    var attention = false
    var active = false
    var multiline = false
    var sessionSelection = false
    var leading: AnyView?
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    private typealias Design = Theme.Sidebar

    var body: some View {
        Button(action: action) {
            HStack(spacing: Design.labelSpacing) {
                Group {
                    if let leading {
                        leading
                    } else {
                        SidebarRowIcon(icon: icon, attention: attention, active: active)
                    }
                }
                    .frame(width: Design.iconWidth)
                content()
            }
            .padding(.horizontal, Design.rowInset)
            .padding(.vertical, multiline ? Design.multilineInset : Design.singleLineInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if selected {
                    let shape = RoundedRectangle(cornerRadius: Design.rowRadius)
                    if sessionSelection {
                        shape.fill(Theme.SessionSelection.fill)
                            .overlay { shape.strokeBorder(Theme.SessionSelection.border) }
                    } else {
                        shape.fill((attention ? Color.orange : Theme.accent).opacity(Design.selectionOpacity))
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sessionControlHover()
    }
}

struct SidebarRowIcon: View {
    let icon: String
    let attention: Bool
    let active: Bool

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: active ? Theme.Sidebar.activeIconSize : Theme.Sidebar.iconSize, weight: .medium))
            .foregroundStyle(active ? Color.green : attention ? Color.orange : Color.secondary)
            .accessibilityHidden(true)
    }
}

struct FullWidthDisclosureGroupStyle: DisclosureGroupStyle {
    var indentsContent = true
    var animatesExpansion = true
    var minimumHeaderHeight: CGFloat? = nil
    var alignsIndicatorToFirstLine = false
    private let indicatorWidth: CGFloat = 12
    private let spacing: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(animatesExpansion ? .default : nil) { configuration.isExpanded.toggle() }
            } label: {
                HStack(alignment: alignsIndicatorToFirstLine ? .firstTextBaseline : .center, spacing: spacing) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: indicatorWidth)
                        .accessibilityHidden(true)
                    configuration.label
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Theme.disclosureHeaderPadding)
                .frame(minHeight: minimumHeaderHeight)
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
    func sessionActionSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.SessionAction.radius, style: .continuous)
        let shadowRadius: CGFloat = 1
        let shadowOffset: CGFloat = 1
        // Bound both shadow and disabled-label compositing, with space for the focus ring.
        let bleed = shadowRadius * 3 + abs(shadowOffset)
        return self
            .background {
                shape.fill(Color(nsColor: .controlColor))
                    .shadow(color: .black.opacity(0.14), radius: shadowRadius, y: shadowOffset)
            }
            .overlay { shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5).allowsHitTesting(false) }
            .compositingGroup()
            .padding(bleed).clipped().padding(-bleed)
    }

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

struct SessionActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body)
            .lineLimit(1)
            .padding(.horizontal, Theme.SessionAction.inset)
            .frame(height: Theme.SessionAction.height)
            .contentShape(Rectangle())
            .background {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: Theme.SessionAction.radius).fill(.primary.opacity(0.12))
                }
            }
            .opacity(enabled ? 1 : 0.45)
            .sessionControlHover()
    }
}
