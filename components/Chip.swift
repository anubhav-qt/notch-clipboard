import SwiftUI

/// A small outlined squircle label. Optional action makes it clickable with subtle hover feedback.
struct Chip: View {
    let text: String
    let help: String
    var color: Color = Theme.dimText
    var action: (() -> Void)? = nil
    @State private var hovered = false

    private var borderOpacity: Double {
        if action != nil && hovered {
            return 0.85
        }
        return 0.45
    }

    private var fillColor: Color {
        if action != nil && hovered {
            return color.opacity(0.12)
        }
        return .clear
    }

    var body: some View {
        if let action {
            Button(action: action) {
                chipLabel
                    .background(HoverRegion(cornerRadius: 6) { hovered = $0 })
            }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(help)
        } else {
            chipLabel
                .help(help)
                .accessibilityLabel(help)
        }
    }

    private var chipLabel: some View {
        Text(text)
            .font(panelFont(10.5, weight: .medium))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fillColor))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(color.opacity(borderOpacity), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
