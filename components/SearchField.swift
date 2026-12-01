import SwiftUI

/// Search under the title row; it fills the width the category tabs leave. Return copies the focused or first result.
struct SearchField: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    var focusTrigger: Int = 0
    var blurTrigger: Int = 0
    let onSubmit: () -> Void
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.faintText)
            TextField("Search", text: $text)
                .textFieldStyle(.plain)
                .font(panelFont(12.5))
                .focused($fieldFocused)
                .accessibilityLabel("Search clipboard")
                .onSubmit(onSubmit)
                .onChange(of: fieldFocused) { _, focused in
                    if isFocused != focused {
                        isFocused = focused
                    }
                }
                .onChange(of: focusTrigger) { _, _ in
                    fieldFocused = true
                }
                .onChange(of: blurTrigger) { _, _ in
                    fieldFocused = false
                }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.faintText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 11)
        .frame(minWidth: 140, maxWidth: .infinity, minHeight: 34, maxHeight: 34)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.card))
    }
}
