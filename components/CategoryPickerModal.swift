import SwiftUI

/// Modal opened by clicking a clip's category chip: pick an existing category or create a new one.
struct CategoryPickerModal: View {
    @ObservedObject var model: ClipboardModel
    @Environment(\.accent) private var accent
    @State private var newName = ""
    @State private var problem: String?

    private static let rowHeight: CGFloat = 28
    private static let maxVisibleRows = 6

    private var clipID: String? { model.categoryPickerClipID }
    private var currentID: String? { model.categoryPickerCurrentID }
    private var canAdd: Bool { model.categoryList.categories.count < ClipCategory.maxCount }

    private var listHeight: CGFloat {
        let count = model.categoryList.categories.count
        let shown = min(count, Self.maxVisibleRows)
        var height = CGFloat(shown) * Self.rowHeight
        if count > Self.maxVisibleRows {
            height += Self.rowHeight / 2
        }
        return max(Self.rowHeight, height)
    }

    private var trimmedName: String {
        newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.72)
                .contentShape(Rectangle())
                .onTapGesture { model.closeCategoryPicker() }
                .accessibilityLabel("Dismiss category picker")
            VStack(alignment: .leading, spacing: 10) {
                Text("Category")
                    .font(panelFont(13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 9)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.categoryList.categories, id: \.id) { category in
                            DropdownRow(title: category.name, isChecked: currentID == category.id) {
                                if let clipID {
                                    model.assignCategory(category.id, to: clipID)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, -5)
                .frame(height: listHeight)
                .scrollIndicators(.hidden)
                if canAdd {
                    Rectangle().fill(Theme.line).frame(height: 1)
                    HStack(spacing: 8) {
                        TextField("New category", text: $newName)
                            .textFieldStyle(.plain)
                            .font(panelFont(12.5))
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.06)))
                            .onChange(of: newName) { _, typed in
                                let capped = String(typed.prefix(ClipCategory.maxNameLength))
                                if capped != typed {
                                    newName = capped
                                    return
                                }
                                problem = nil
                            }
                            .onSubmit(createAndAssign)
                            .accessibilityLabel("New category name")
                        PanelButton(title: "Add", primary: true, height: 26, action: createAndAssign)
                            .frame(width: 60)
                            .disabled(trimmedName.isEmpty)
                    }
                    if let problem {
                        Text(problem)
                            .font(panelFont(11))
                            .foregroundStyle(Theme.problem)
                            .padding(.horizontal, 2)
                    }
                }
            }
            .padding(14)
            .frame(width: 310)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(accent.opacity(0.3), lineWidth: 0.7).allowsHitTesting(false))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onTapGesture {}
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Choose category")
            .padding(.top, model.notchHeight)
        }
    }

    private func createAndAssign() {
        guard let clipID else { return }
        problem = model.createCategory(named: newName, for: clipID)
    }
}
