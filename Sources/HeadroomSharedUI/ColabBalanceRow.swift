import SwiftUI
#if SWIFT_PACKAGE
import HeadroomCore
import HeadroomWidgetSharedUI
#elseif canImport(HeadroomCore)
import HeadroomCore
#endif

/// The Colab balance under an Antigravity account's meters: the meter row's label and numeral
/// type with no gauge, because a balance has no limit to fill against and no reset. The
/// number ends on the meters' numeral axis; "units" sits where they print "left" and may run
/// past the reserved suffix column, which is sized for the meters' terms (CA-P11).
///
/// Colab refill plan (KTD4): shared so the phone draws the same line, and rendered from Core's
/// `ColabBalanceRecipe`. The gray text after the label is the refill countdown and nothing
/// else (R2, R3), in the meters' countdown recipe and slot; with no billing day it is absent.
/// The recipe's tooltip explains the refill and carry-over (R4); the phone has no hover and
/// reads the same words through VoiceOver. Micro and Full draw it alike: one line, no gauge,
/// so the row's height never changes with the countdown.
public struct ColabBalanceRow: View {
    public let recipe: ColabBalanceRecipe
    /// The numeral's dimmed ink, as a stale meter's (`UsageBarView.dimmed`).
    public var dimmed: Bool = false
    /// A remembered account's row: the label takes `.secondary` and the countdown steps one
    /// notch under it, as `UsageBarView.dimsLabels` does.
    public var dimsLabels: Bool = false
    /// KTD3: the phone's one type unit; the Mac passes 1.
    public var scale: CGFloat = 1
    /// P3: the meters' shape when the row shares their columns up to the card's edge.
    public let cardEdgeShape: GaugeShape?
    private var alignsToCardEdge: Bool { cardEdgeShape != nil }

    public init(
        recipe: ColabBalanceRecipe,
        dimmed: Bool = false,
        dimsLabels: Bool = false,
        scale: CGFloat = 1,
        cardEdgeShape: GaugeShape? = nil
    ) {
        self.recipe = recipe
        self.dimmed = dimmed
        self.dimsLabels = dimsLabels
        self.scale = scale
        self.cardEdgeShape = cardEdgeShape
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.headroomTuning) private var tuning

    private var labelSize: CGFloat { tuning.labelSize * scale }
    private var labelWeight: Font.Weight { HeadroomTuning.weight(tuning.labelWeight) }
    private var resetSize: CGFloat { tuning.resetSize * scale }
    private var percentSize: CGFloat { tuning.percentSize * scale }
    private var percentWeight: Font.Weight { HeadroomTuning.weight(tuning.percentWeight) }
    private var gap: CGFloat { alignsToCardEdge ? MicroRowLayout.gap : tuning.meterGap * scale }

    public var body: some View {
        let _ = SharedBenchCounters.hit("ColabBalanceRow")
        HStack(alignment: .firstTextBaseline, spacing: gap) {
            Text(ColabBalanceText.label)
                .font(.system(size: labelSize, weight: labelWeight))
                .foregroundStyle(labelInk)
                .lineLimit(1)
                // OA1: the same optical leading the meter labels above take, so "Colab" starts
                // on their x rather than its round C sitting ~2pt in.
                .widgetOpticalLeading(ColabBalanceText.label, size: labelSize, weight: labelWeight)
            if alignsToCardEdge { Spacer(minLength: 0) }
            if let countdown = recipe.countdownText {
                // R3: the meters' countdown recipe (`UsageBarView.resetLabel`), one gap after
                // the label, so "3d" reads as one column with the meters' countdowns above.
                Text(countdown)
                    .font(.system(size: resetSize).monospacedDigit())
                    .foregroundStyle(countdownInk)
                    .lineLimit(1)
                    .fixedSize()
            }
            if !alignsToCardEdge { Spacer(minLength: gap) }
            HStack(alignment: .firstTextBaseline, spacing: MeterSuffixColumn.gap * scale) {
                Text(recipe.numberText)
                    .font(.system(size: percentSize, weight: percentWeight).monospacedDigit())
                    .foregroundStyle(dimmed || dimsLabels ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                if alignsToCardEdge {
                    units
                } else {
                    MeterSuffixLabel(term: "", isVisible: false, scale: scale)
                        .overlay(alignment: .leading) { units }
                }
            }
            .fixedSize()
            .frame(minWidth: cardEdgeShape.map(MicroRowLayout.valueWidth(for:)), alignment: .trailing)
        }
        // R4: the refill and carry-over, plus Colab's running report while live. Without
        // either the line keeps #286's explanation of why it has no meter.
        .help(recipe.tooltipText ?? ColabBalanceText.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(recipe.spokenText)
    }

    /// U8: a remembered row's label takes the dimmed numeral's ink, as a meter's does.
    private var units: some View {
        Text(ColabBalanceText.term)
            .font(.system(size: MeterSuffixColumn.size * scale))
            .foregroundStyle(ProviderStyle.tertiaryText(scheme: scheme))
            .lineLimit(1)
            .fixedSize()
    }

    private var labelInk: AnyShapeStyle {
        dimsLabels ? AnyShapeStyle(.secondary) : AnyShapeStyle(ProviderStyle.meterLabelInk(scheme: scheme))
    }

    /// The meters' countdown ink (`UsageBarView.countdownInk`); a remembered row's steps one
    /// notch under its `.secondary` label (`UsageBarView.hintInk`).
    private var countdownInk: Color {
        dimsLabels ? Color.secondary.opacity(0.72) : ProviderStyle.meterCountdownInk(scheme: scheme)
    }
}
