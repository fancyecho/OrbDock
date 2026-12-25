import AppKit
import SwiftUI

// MARK: - Pages

/// What a preferences page is made of: native grouped rows that dissolve on their way up into the
/// toolbar, so they never run through the tabs and the window's buttons.
struct PreferencesForm<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { geometry in
            let toolbar = geometry.safeAreaInsets.top
            Form(content: content)
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(
                            stops: [.init(color: .clear, location: 0.68), .init(color: .black, location: 1)],
                            startPoint: .top, endPoint: .bottom
                        )
                        .frame(height: toolbar + 10)
                        Color.black
                    }
                    .ignoresSafeArea()
                }
        }
    }
}

/// An explanation under a section. Forms push the last line of wrapped text to the far side, so
/// this pins every line to the near one.
struct Footnote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.dock(.caption))
            .foregroundStyle(.secondary)
            .lineSpacing(1.5)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Rows

/// A symbol on a quiet tile, at the head of a row. It takes on colour while what it stands for is on.
struct RowIcon: View {
    let symbol: String
    var tint: Color?

    static let size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(tint ?? .secondary)
            .frame(width: Self.size, height: Self.size)
            .background((tint ?? .primary).opacity(tint == nil ? 0.07 : 0.16), in: .rect(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A row's name, with a line about it underneath.
struct RowLabel: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.dock(.body))
            if let detail {
                Text(detail)
                    .font(.dock(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A setting and a line about it, with its control in the middle of the row's height. (A form lines
/// controls up with the first line of text, which leaves them riding high beside two.)
struct SettingRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 16) {
            RowLabel(title: title, detail: detail)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            control()
                .labelsHidden()
                .accessibilityHint(detail ?? "")
        }
    }
}

/// Something that can be switched on, explained where the switch is.
struct FeatureToggle: View {
    let title: String
    let detail: String
    let symbol: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 11) {
            RowIcon(symbol: symbol, tint: isOn ? .accentColor : nil)
                .animation(.easeOut(duration: 0.15), value: isOn)
            SettingRow(title: title, detail: detail) { Toggle(title, isOn: $isOn) }
        }
        .padding(.vertical, 1)
    }
}

/// Something is in the way of a setting, and a button that sees to it.
struct RowNotice: View {
    let text: String
    var actionTitle: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(OrbAccents.transientAmber)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let actionTitle {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
        .font(.dock(.caption))
    }
}

/// A slider between a small and a large picture of what it changes, and the value it is at.
struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?
    let symbol: String
    let label: String

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 9))
                Slider(value: stepped, in: range) { Text(title) }
                    .labelsHidden()
                    .frame(width: 200)
                    .accessibilityValue(label)
                Image(systemName: symbol)
                    .font(.system(size: 14))
                Text(label)
                    .font(.dock(.body).monospacedDigit())
                    .frame(width: 46, alignment: .trailing)
            }
            .foregroundStyle(.secondary)
        }
    }

    /// Steps without the row of tick marks a stepped `Slider` draws.
    private var stepped: Binding<Double> {
        guard let step else { return $value }
        return Binding(get: { value }, set: { value = ($0 / step).rounded() * step })
    }
}

/// Keys and gestures, each on its own cap.
struct KeyCaps: View {
    let caps: [String]

    init(_ caps: String...) { self.caps = caps }
    init(_ caps: [String]) { self.caps = caps }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(caps.enumerated()), id: \.offset) { _, cap in
                Text(cap)
                    .font(.dock(.caption, .medium))
                    .foregroundStyle(.primary)
                    .frame(minWidth: 10)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.055), in: .rect(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                    }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Choosing By Eye

/// Options as pictures side by side. How something looks or moves is chosen by looking at it.
struct PictureChoice<Option: Identifiable & Equatable, Picture: View>: View {
    let title: String
    let options: [Option]
    @Binding var selection: Option
    var height: CGFloat = 78
    let name: (Option) -> String
    @ViewBuilder let picture: (Option) -> Picture

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.dock(.body))
            HStack(spacing: 14) {
                ForEach(options) { option in
                    let isSelected = option == selection
                    Button {
                        withAnimation(DockMotion.settle) { selection = option }
                    } label: {
                        VStack(spacing: 8) {
                            picture(option)
                                .frame(maxWidth: .infinity)
                                .frame(height: height)
                                .clipShape(.rect(cornerRadius: 10, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                                }
                                .padding(3.5)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 13.5, style: .continuous)
                                        .strokeBorder(Color.accentColor, lineWidth: 2.5)
                                        .opacity(isSelected ? 1 : 0)
                                }
                            Text(name(option))
                                .font(.dock(.caption, isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(name(option))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            // The rings reach past the pictures, which line up with the text above.
            .padding(.horizontal, -3.5)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// Gives a little under the pointer.
struct PressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(DockMotion.track, value: configuration.isPressed)
    }
}
