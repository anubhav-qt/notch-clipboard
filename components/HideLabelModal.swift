import SwiftUI

/// Modal opened by the row eye button: enter a label shown in place of sensitive text or images.
struct HideLabelModal: View {
    @ObservedObject var model: ClipboardModel
    @Environment(\.accent) private var accent
    @State private var label = ""
    @State private var problem: String?
    @FocusState private var fieldFocused: Bool

    private var clipID: String? { model.hideLabelClipID }

    private var trimmedLabel: String {
        label.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.72)
                .contentShape(Rectangle())
                .onTapGesture { model.closeHideLabelModal() }
                .accessibilityLabel("Dismiss hide label")
            VStack(alignment: .leading, spacing: 12) {
                Text("Hide item")
                    .font(panelFont(13.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                TextField("Label", text: $label)
                    .textFieldStyle(.plain)
                    .font(panelFont(12.5))
                    .focused($fieldFocused)
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.06)))
                    .onChange(of: label) { _, _ in
                        problem = nil
                    }
                    .onSubmit(confirm)
                    .accessibilityLabel("Hidden item label")
                if let problem {
                    Text(problem)
                        .font(panelFont(11))
                        .foregroundStyle(Theme.problem)
                }
                HStack(spacing: 8) {
                    PanelButton(title: "Cancel", height: 28) {
                        model.closeHideLabelModal()
                    }
                    PanelButton(title: "Hide", primary: true, height: 28, action: confirm)
                        .disabled(trimmedLabel.isEmpty)
                }
            }
            .padding(16)
            .frame(width: 280)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(accent.opacity(0.3), lineWidth: 0.7).allowsHitTesting(false))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onTapGesture {}
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Hide item")
            .padding(.top, model.notchHeight)
        }
        .onAppear {
            fieldFocused = true
        }
    }

    private func confirm() {
        guard let clipID else { return }
        problem = model.confirmHide(label: label, for: clipID)
    }
}
