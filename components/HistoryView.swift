import AppKit
import SwiftUI

/// The whole panel: title row, search with category tabs, the list of clips,
/// and in Select mode the bar at the foot.
struct HistoryView: View {
    @ObservedObject var model: ClipboardModel
    var onQuit: () -> Void = { NSApp.terminate(nil) }
    @State private var confirmingClear = false

    /// A modal sheet disables underlying controls. An expanded image blocks clicks without dimming them.
    private var isModalBlocked: Bool {
        model.isConfirmingSavedRemoval
            || model.categoryDraft != nil
            || model.isPickingCategoryForClip
            || model.isLabelingHiddenClip
    }

    private var isInteractionBlocked: Bool {
        isModalBlocked || model.expandedImage != nil
    }

    private var expandProgress: CGFloat {
        if let override = model.imageExpandProgressOverride {
            return override
        }
        return model.isImageExpanded ? 1 : 0
    }

    private var expandAnimation: Animation? {
        if model.imageExpandProgressOverride != nil {
            return nil
        }
        return model.isImageExpanded ? ImageExpandedOverlay.expandAnimation : ImageExpandedOverlay.collapseAnimation
    }

    private var expandedRowIndex: Int? {
        guard let id = model.expandedImage?.clipID else { return nil }
        return model.entries.firstIndex { $0.id == id }
    }

    private func rowPartingOffset(for clipID: String) -> CGFloat {
        guard let expandedIndex = expandedRowIndex else { return 0 }
        guard let index = model.entries.firstIndex(where: { $0.id == clipID }) else { return 0 }
        if index < expandedIndex {
            return -118
        }
        if index > expandedIndex {
            return 165
        }
        return 0
    }

    var body: some View {
        VStack(spacing: 10) {
            titleRow
                .spatialPart(
                    progress: expandProgress,
                    offsetY: -118,
                    scaleDelta: 0.015,
                    fadeSpeed: 1.15,
                    anchor: .top
                )
            if model.isPickingAccent {
                AccentPicker(accent: $model.accent, onReset: model.resetAccent)
                    .spatialPart(progress: expandProgress, offsetY: -118, fadeSpeed: 1.15)
            }
            searchRow
                .spatialPart(
                    progress: expandProgress,
                    offsetY: -118,
                    scaleDelta: 0.015,
                    fadeSpeed: 1.15,
                    anchor: .top
                )
            if let notice = model.notice {
                Text(notice)
                    .font(panelFont(11))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .spatialPart(progress: expandProgress, offsetY: -118, fadeSpeed: 1.15)
            }
            if model.entries.isEmpty {
                EmptyHistory(
                    filter: model.filter,
                    showsSavedOnly: model.showsSavedOnly,
                    categoryName: chosenCategoryName,
                    isSearching: !model.query.isEmpty
                )
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(model.entries) { clip in
                                let isOther = expandedRowIndex != nil && model.expandedImage?.clipID != clip.id
                                ClipRow(clip: clip, model: model, expandProgress: expandProgress)
                                    .id(clip.id)
                                    .spatialPart(
                                        progress: isOther ? expandProgress : 0,
                                        offsetY: isOther ? rowPartingOffset(for: clip.id) : 0,
                                        scaleDelta: 0.015,
                                        fadeSpeed: 1.1
                                    )
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled(model.expandedImage != nil)
                    .onChange(of: model.focusedClipID) { _, id in
                        guard let id else { return }
                        withAnimation(.easeOut(duration: 0.12)) {
                            scrollProxy.scrollTo(id)
                        }
                    }
                }
            }
            if model.isSelecting {
                SelectBar(model: model)
            }
        }
        .animation(expandAnimation, value: model.isImageExpanded)
        .padding(.horizontal, 18)
        .padding(.bottom, 12)
        .padding(.top, max(17, model.notchHeight + 10))
        .overlayPreferenceValue(MenuAnchorKey.self) { anchors in
            GeometryReader { proxy in
                openMenu(anchors: anchors, in: proxy)
            }
        }
        .disabled(isModalBlocked)
        .allowsHitTesting(!isInteractionBlocked)
        .accessibilityHidden(isInteractionBlocked)
        .foregroundStyle(Theme.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.panel)
        .overlay {
            ImageHoverPreviewOverlay(model: model, hoverPreview: model.hoverPreview)
        }
        .overlay {
            if model.isConfirmingSavedRemoval {
                SavedRemovalConfirmation(model: model)
            } else if model.categoryDraft != nil {
                CategoryEditor(model: model)
            } else if model.isPickingCategoryForClip {
                CategoryPickerModal(model: model)
            } else if model.isLabelingHiddenClip {
                HideLabelModal(model: model)
            } else if let expanded = model.expandedImage {
                ImageExpandedOverlay(model: model, expanded: expanded)
            }
        }
        .coordinateSpace(name: "panel")
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 15, bottomLeadingRadius: 24, bottomTrailingRadius: 24, topTrailingRadius: 15))
        .environment(\.accent, model.accent.color)
        .preferredColorScheme(.dark)
        .alert("Clear clipboard history?", isPresented: $confirmingClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) { model.clear() }
        } message: {
            Text("Saved items and the current system clipboard are kept.")
        }
    }

    private var chosenCategoryName: String? {
        model.categoryList.category(id: model.categoryID)?.name
    }

    private var titleRow: some View {
        HStack(spacing: 4) {
            SquircleToggle(filter: $model.filter)
            Spacer()
            IconButton(
                symbol: model.showsSavedOnly ? "bookmark.fill" : "bookmark",
                label: "Saved",
                isActive: model.showsSavedOnly
            ) {
                model.showsSavedOnly.toggle()
            }
            IconButton(symbol: "paintpalette", label: "Accent colour", isActive: model.isPickingAccent) {
                model.isPickingAccent.toggle()
            }
            IconButton(symbol: "checkmark.rectangle.stack", label: "Select items", isActive: model.isSelecting) {
                model.toggleSelectMode()
            }
            IconButton(symbol: "trash", label: "Clear History") { confirmingClear = true }
            IconButton(symbol: "gearshape", label: "Settings", isActive: model.openMenu == .settings) {
                model.toggleMenu(.settings)
            }
            .menuAnchor(.settings)
        }
    }

    /// Search takes whatever width the tabs leave.
    private var searchRow: some View {
        HStack(spacing: 8) {
            SearchField(
                text: $model.query,
                isFocused: $model.isSearchFocused,
                focusTrigger: model.focusSearchTrigger,
                blurTrigger: model.blurSearchTrigger,
                onSubmit: chooseFirstResult
            )
            if model.categoriesAvailable {
                CategoryTabs(model: model)
                    .layoutPriority(1)
            }
        }
    }

    /// The open dropdown, under its button with right edges lined up. A click anywhere else closes it.
    @ViewBuilder private func openMenu(anchors: [PanelMenu: Anchor<CGRect>], in proxy: GeometryProxy) -> some View {
        if let menu = model.openMenu, let anchor = anchors[menu] {
            let button = proxy[anchor]
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { model.openMenu = nil }
                menuContent(menu)
                    .offset(x: button.maxX - Dropdown<EmptyView>.width, y: button.maxY + 4)
            }
        }
    }

    @ViewBuilder private func menuContent(_ menu: PanelMenu) -> some View {
        switch menu {
        case .more:
            MoreMenu(model: model)
        case .settings:
            SettingsMenu(model: model, onQuit: onQuit)
        }
    }

    private func chooseFirstResult() {
        model.confirmFocusedOrSelection()
    }
}

/// One line of text when the list is empty. No icon.
private struct EmptyHistory: View {
    let filter: ClipboardFilter
    let showsSavedOnly: Bool
    let categoryName: String?
    let isSearching: Bool

    private var message: String {
        if isSearching {
            return "No matching items"
        }
        if showsSavedOnly {
            return "No saved items"
        }
        if let categoryName {
            return "No \(categoryName) items"
        }
        return "No items yet"
    }

    var body: some View {
        Text(message)
            .font(panelFont(14, weight: .medium))
            .foregroundStyle(Theme.dimText)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Lets the first click on an inactive panel act on the control under it.
final class HostingView: NSHostingView<HistoryView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
