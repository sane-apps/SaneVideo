import SwiftUI

extension Binding where Value: BinaryFloatingPoint & Sendable {
    /// Snaps to whole steps. `Slider(step:)` does too, but draws a smear of tick dots under the track.
    func rounded(to step: Value) -> Binding<Value> {
        Binding(
            get: { wrappedValue },
            set: { wrappedValue = ($0 / step).rounded() * step }
        )
    }
}

/// A slider with header label, current value display, and optional range hints
struct LabeledSliderControl: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let valueFormatter: (Double) -> String
    var minLabel: String?
    var maxLabel: String?
    let accessibilityID: String

    init(
        label: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 0.1,
        valueFormatter: @escaping (Double) -> String,
        minLabel: String? = nil,
        maxLabel: String? = nil,
        accessibilityID: String
    ) {
        self.label = label
        self._value = value
        self.range = range
        self.step = step
        self.valueFormatter = valueFormatter
        self.minLabel = minLabel
        self.maxLabel = maxLabel
        self.accessibilityID = accessibilityID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label)
                    .font(Theme.Typography.support)
                Spacer()
                Text(valueFormatter(value))
                    .font(Theme.Typography.support.monospacedDigit())
                    .foregroundStyle(Theme.Colors.textPrimary)
            }

            Slider(value: $value.rounded(to: step), in: range)
                .accessibilityIdentifier(accessibilityID)

            if minLabel != nil || maxLabel != nil {
                HStack {
                    if let minLabel = minLabel {
                        Text(minLabel)
                            .font(.system(size: Theme.Typography.fontSizeXS))
                            .foregroundStyle(Theme.Colors.textPrimary.opacity(0.8))
                    }
                    Spacer()
                    if let maxLabel = maxLabel {
                        Text(maxLabel)
                            .font(.system(size: Theme.Typography.fontSizeXS))
                            .foregroundStyle(Theme.Colors.textPrimary.opacity(0.8))
                    }
                }
            }
        }
    }
}

/// Integer version of LabeledSliderControl
struct LabeledIntSliderControl: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let valueFormatter: (Int) -> String
    var minLabel: String?
    var maxLabel: String?
    let accessibilityID: String

    @State private var doubleValue: Double = 0

    init(
        label: String,
        value: Binding<Int>,
        range: ClosedRange<Int>,
        valueFormatter: @escaping (Int) -> String = { "\($0)" },
        minLabel: String? = nil,
        maxLabel: String? = nil,
        accessibilityID: String
    ) {
        self.label = label
        self._value = value
        self.range = range
        self.valueFormatter = valueFormatter
        self.minLabel = minLabel
        self.maxLabel = maxLabel
        self.accessibilityID = accessibilityID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label)
                    .font(Theme.Typography.support)
                Spacer()
                Text(valueFormatter(value))
                    .font(Theme.Typography.support.monospacedDigit())
                    .foregroundStyle(Theme.Colors.textPrimary)
            }

            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { value = Int($0.rounded()) }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound)
            )
            .accessibilityIdentifier(accessibilityID)

            if minLabel != nil || maxLabel != nil {
                HStack {
                    if let minLabel = minLabel {
                        Text(minLabel)
                            .font(.system(size: Theme.Typography.fontSizeXS))
                            .foregroundStyle(Theme.Colors.textPrimary.opacity(0.8))
                    }
                    Spacer()
                    if let maxLabel = maxLabel {
                        Text(maxLabel)
                            .font(.system(size: Theme.Typography.fontSizeXS))
                            .foregroundStyle(Theme.Colors.textPrimary.opacity(0.8))
                    }
                }
            }
        }
    }
}
