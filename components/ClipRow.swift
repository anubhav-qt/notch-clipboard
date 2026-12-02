import AppKit
import SwiftUI

/// One clip as a flat card: preview, text, details and a bookmark.
/// In Select mode the bookmark becomes a numbered box and a tap picks the row.
struct ClipRow: View {
    let clip: Clip
    @ObservedObject var model: ClipboardModel
    var expandProgress: CGFloat = 0
    @Environment(\.accent) private var accent
    @State private var hovered = false

    private var isExpandingRow: Bool {
        model.expandedImage?.clipID == clip.id
    }

    private var ownRowProgress: CGFloat {
        isExpandingRow ? expandProgress : 0
    }

    private var isFocused: Bool {
        model.focusedClipID == clip.id
    }

    private var fill: Color {
        if hovered || isFocused {
            return Theme.cardHover
        }
        return Theme.card
    }

    private var pickNumber: Int? {
        model.selection?.number(of: clip.id)
    }

    private var isDimmed: Bool {
        model.selection?.isDimmed(kind: clip.kind) ?? false
    }

    private var outline: Color {
        if pickNumber != nil {
            return accent.opacity(0.8)
        }
        if isFocused {
            return accent.opacity(0.55)
        }
        return .clear
    }

    private var label: String {
        if model.isSelecting {
            return "Select \(clip.kind): \(clip.title)"
        }
        return "Copy \(clip.kind): \(clip.title)"
    }

    var body: some View {
        HStack(spacing: 12) {
            if let thumbnail = model.thumbnail(clip) {
                if clip.isHidden {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .allowsHitTesting(false)
                } else {
                    ImagePreview(clip: clip, image: thumbnail, model: model, onShiftClick: shiftPicked)
                        .allowsHitTesting(!model.isSelecting)
                }
            }
            ClipText(clip: clip, model: model, onShiftClick: shiftPicked)
                .spatialPart(
                    progress: ownRowProgress,
                    offsetX: 48,
                    offsetY: 0,
                    scaleDelta: 0.015,
                    fadeSpeed: 2.8
                )
        }
        .padding(.leading, 12)
        .padding(.trailing, model.isSelecting ? 46 : 82)
        .padding(.vertical, 9)
        .background {
            Button(action: tapped) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(fill)
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .spatialPart(
                progress: ownRowProgress,
                offsetX: 0,
                offsetY: 0,
                scaleDelta: 0,
                fadeSpeed: 2.4
            )
        }
        .overlay(alignment: .trailing) {
            if model.isSelecting {
                PickBox(number: pickNumber)
                    .padding(.trailing, 13)
                    .allowsHitTesting(false)
            } else {
                HStack(spacing: 1) {
                    EyeButton(isHidden: clip.isHidden) {
                        if Self.isShiftClick() {
                            shiftPicked()
                        } else {
                            model.toggleHidden(clip)
                        }
                    }
                    DeleteButton {
                        if Self.isShiftClick() {
                            shiftPicked()
                        } else {
                            model.delete(clip)
                        }
                    }
                    BookmarkButton(isSaved: clip.isSaved) {
                        if Self.isShiftClick() {
                            shiftPicked()
                        } else {
                            model.toggleSaved(clip)
                        }
                    }
                }
                .padding(.trailing, 8)
                .spatialPart(
                    progress: ownRowProgress,
                    offsetX: 36,
                    offsetY: 0,
                    scaleDelta: 0.015,
                    fadeSpeed: 2.8
                )
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(outline, lineWidth: 1).allowsHitTesting(false))
        .opacity(isDimmed ? 0.35 : 1)
        .background(HoverRegion(cornerRadius: 9) { hovered = $0 })
        .modifier(ClipDragModifier(enabled: !model.isSelecting) {
            model.hoveredImage = nil
            return model.itemProvider(for: clip) ?? NSItemProvider()
        })
    }

    static func isShiftClick(
        event: NSEvent? = NSApp.currentEvent,
        fallbackFlags: NSEvent.ModifierFlags = NSEvent.modifierFlags
    ) -> Bool {
        let flags = event?.modifierFlags ?? fallbackFlags
        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        return flags.intersection(relevant) == .shift
    }

    private func tapped() {
        let shiftHeld = Self.isShiftClick()
        if model.isSelecting || shiftHeld {
            clearNonSearchTextFocus()
        }
        model.handleRowClick(clip, shiftHeld: shiftHeld)
    }

    private func shiftPicked() {
        clearNonSearchTextFocus()
        model.handleRowClick(clip, shiftHeld: true)
    }

    private func clearNonSearchTextFocus() {
        if !model.isSearchFocused, let window = NSApp.keyWindow, window.firstResponder is NSTextView {
            window.makeFirstResponder(nil)
        }
    }
}

/// An empty squircle; once picked it shows the paste order.
private struct PickBox: View {
    let number: Int?
    @Environment(\.accent) private var accent

    private var border: Color {
        if number != nil {
            return accent
        }
        return Theme.faintText
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(border, lineWidth: 1.2)
            if let number {
                Text("\(number)")
                    .font(panelFont(10.5, weight: .semibold))
                    .foregroundStyle(accent)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

/// Holds the thumbnail's latest frame inside the panel without triggering view redraws on scroll.
private final class ThumbnailFrameBox {
    var rect: CGRect = .zero
}

/// Copied images show the picture itself. Hovering previews it beside the cursor; clicking expands it smoothly.
private struct ImagePreview: View {
    let clip: Clip
    let image: NSImage
    @ObservedObject var model: ClipboardModel
    let onShiftClick: () -> Void
    @State private var frameBox = ThumbnailFrameBox()

    private var isExpanding: Bool {
        model.expandedImage?.clipID == clip.id
    }

    var body: some View {
        Button {
            if ClipRow.isShiftClick() {
                onShiftClick()
            } else {
                model.expandImage(clipID: clip.id, sourceRect: frameBox.rect)
            }
        } label: {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .frame(width: 42, height: 42)
                .opacity(isExpanding ? 0 : 1)
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .background(
                    GeometryReader { proxy in
                        let rect = proxy.frame(in: .named("panel"))
                        let _ = { frameBox.rect = rect }()
                        Color.clear
                            .onAppear { frameBox.rect = rect }
                            .onChange(of: rect) { _, updated in
                                frameBox.rect = updated
                            }
                    }
                )
                .background(
                    HoverRegion(cornerRadius: 7, onChange: { inside in
                        if !inside {
                            model.clearHoveredImage(clipID: clip.id)
                        }
                    }, onMove: { cursor in
                        model.updateHoveredImage(clipID: clip.id, cursor: cursor)
                    })
                )
        }
        .buttonStyle(.plain)
        .help("Preview image")
        .accessibilityLabel("Preview image: \(clip.title)")
    }
}

private struct ClipText: View {
    let clip: Clip
    @ObservedObject var model: ClipboardModel
    let onShiftClick: () -> Void
    @Environment(\.accent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(clip.title)
                .font(panelFont(12.5))
                .foregroundStyle(Theme.text)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .allowsHitTesting(false)
            HStack(spacing: 5) {
                if let category = clip.categoryName {
                    Chip(text: category, help: "Category: \(category)", color: accent) {
                        if ClipRow.isShiftClick() {
                            onShiftClick()
                        } else {
                            model.openCategoryPicker(for: clip)
                        }
                    }
                    .allowsHitTesting(!model.isSelecting)
                }
                Spacer(minLength: 4)
                    .allowsHitTesting(false)
                Text(ClipboardAge.label(created: clip.created))
                    .font(panelFont(10.5))
                    .foregroundStyle(Theme.dimText)
                    .lineLimit(1)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Open eye by default; crossed out in accent when hidden behind a user label.
private struct EyeButton: View {
    let isHidden: Bool
    let action: () -> Void
    @Environment(\.accent) private var accent
    @State private var hovered = false

    private var symbol: String {
        if isHidden {
            return "eye.slash"
        }
        return "eye"
    }

    private var color: Color {
        if hovered {
            return accent.opacity(0.75)
        }
        if isHidden {
            return accent
        }
        return Theme.faintText
    }

    private var label: String {
        if isHidden {
            return "Show item"
        }
        return "Hide item"
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(color)
                .frame(width: 22, height: 32)
                .contentShape(Rectangle())
                .background(HoverRegion(cornerRadius: 4) { hovered = $0 })
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Uses the same trash icon as Clear History, sitting to the left of the bookmark on each row.
private struct DeleteButton: View {
    let action: () -> Void
    @Environment(\.accent) private var accent
    @State private var hovered = false

    private var color: Color {
        if hovered {
            return accent.opacity(0.75)
        }
        return Theme.faintText
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: "trash")
                .font(.system(size: 12))
                .foregroundStyle(color)
                .frame(width: 22, height: 32)
                .contentShape(Rectangle())
                .background(HoverRegion(cornerRadius: 4) { hovered = $0 })
        }
        .buttonStyle(.plain)
        .help("Delete item")
        .accessibilityLabel("Delete item")
    }
}

/// Attaches drag-out support to a clip row when Select mode is off.
private struct ClipDragModifier: ViewModifier {
    let enabled: Bool
    let provider: () -> NSItemProvider

    func body(content: Content) -> some View {
        if enabled {
            content.onDrag(provider)
        } else {
            content
        }
    }
}

/// Unsaved: grey outline. Saved: filled accent. Hovered: dim accent.
private struct BookmarkButton: View {
    let isSaved: Bool
    let action: () -> Void
    @Environment(\.accent) private var accent
    @State private var hovered = false

    private var symbol: String {
        if isSaved {
            return "bookmark.fill"
        }
        return "bookmark"
    }

    private var color: Color {
        if hovered {
            return accent.opacity(0.6)
        }
        if isSaved {
            return accent
        }
        return Theme.faintText
    }

    private var label: String {
        if isSaved {
            return "Remove from Saved"
        }
        return "Save item"
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(color)
                .frame(width: 22, height: 32)
                .contentShape(Rectangle())
                .background(HoverRegion(cornerRadius: 4) { hovered = $0 })
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
