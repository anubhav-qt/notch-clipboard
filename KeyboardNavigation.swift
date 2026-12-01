import AppKit

/// Virtual key codes for Notch Clipboard keyboard navigation.
/// Using hardware key codes keeps Option+s and Option+d working across macOS Option-key layouts.
enum PanelKeyCode {
    static let s: UInt16 = 1
    static let d: UInt16 = 2
    static let q: UInt16 = 12
    static let e: UInt16 = 14
    static let i: UInt16 = 34
    static let returnKey: UInt16 = 36
    static let l: UInt16 = 37
    static let j: UInt16 = 38
    static let k: UInt16 = 40
    static let slash: UInt16 = 44
    static let escape: UInt16 = 53
    static let enter: UInt16 = 76
    static let leftArrow: UInt16 = 123
    static let rightArrow: UInt16 = 124
    static let downArrow: UInt16 = 125
    static let upArrow: UInt16 = 126
}

/// Outcome of inspecting one key press while the panel is open.
enum PanelKeyOutcome: Equatable {
    case passThrough
    case handled
    case focusSearch
    case blurSearch
    case closePanel
}

/// Pure, unit-testable keyboard router for the open panel.
@MainActor enum PanelKeyHandler {
    private static let relevantModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    static func handle(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isEditingText: Bool,
        model: ClipboardModel
    ) -> PanelKeyOutcome {
        let flags = modifiers.intersection(relevantModifiers)
        let isReturn = keyCode == PanelKeyCode.returnKey || keyCode == PanelKeyCode.enter

        // Confirmation dialog owns Return and Escape before anything else.
        if model.isConfirmingSavedRemoval {
            if keyCode == PanelKeyCode.escape {
                model.cancelSavedRemoval()
                return .handled
            }
            if isReturn && flags.isEmpty {
                model.finishSavedRemoval(remove: true)
                return .handled
            }
            return .passThrough
        }

        // Expanded image preview intercepts Escape and blocks navigation behind it.
        if model.expandedImage != nil {
            if keyCode == PanelKeyCode.escape {
                model.collapseExpandedImage()
                return .handled
            }
            return .handled
        }

        // Category chip modal, hide label modal, and category editor own typing; Escape closes them.
        if model.isPickingCategoryForClip {
            if keyCode == PanelKeyCode.escape {
                model.closeCategoryPicker()
                return .handled
            }
            return .passThrough
        }
        if model.isLabelingHiddenClip {
            if keyCode == PanelKeyCode.escape {
                model.closeHideLabelModal()
                return .handled
            }
            return .passThrough
        }
        if model.categoryDraft != nil {
            if keyCode == PanelKeyCode.escape {
                model.cancelCategoryDraft()
                return .handled
            }
            return .passThrough
        }

        // Open dropdown menus close on Escape.
        if model.openMenu != nil {
            if keyCode == PanelKeyCode.escape {
                model.openMenu = nil
                return .handled
            }
            return .passThrough
        }

        // While typing inside Search or another text field, keep letters for text entry.
        if isEditingText {
            if keyCode == PanelKeyCode.escape {
                if model.isSearchFocused {
                    model.clearSearchFocus()
                    return .blurSearch
                }
                return .blurSearch
            }
            if model.isSearchFocused {
                let allowArrows = flags.isEmpty || flags == .shift
                if allowArrows && keyCode == PanelKeyCode.upArrow {
                    model.moveFocus(by: -1)
                    return .handled
                }
                if allowArrows && keyCode == PanelKeyCode.downArrow {
                    model.moveFocus(by: 1)
                    return .handled
                }
                if isReturn && flags == .shift {
                    model.pickFocusedClip()
                    return .handled
                }
                if isReturn && flags.isEmpty {
                    model.confirmFocusedOrSelection()
                    return .handled
                }
            }
            return .passThrough
        }

        if keyCode == PanelKeyCode.escape {
            if model.isSelecting {
                model.cancelSelection()
                return .handled
            }
            return .closePanel
        }

        if flags == .option {
            if keyCode == PanelKeyCode.s {
                model.toggleSavedFocusedClip()
                return .handled
            }
            if keyCode == PanelKeyCode.d {
                model.deleteFocusedClip()
                return .handled
            }
            return .passThrough
        }

        guard flags.isEmpty || flags == .shift else {
            return .passThrough
        }

        switch keyCode {
        case PanelKeyCode.i, PanelKeyCode.upArrow:
            model.moveFocus(by: -1)
            return .handled
        case PanelKeyCode.k, PanelKeyCode.downArrow:
            model.moveFocus(by: 1)
            return .handled
        case PanelKeyCode.j, PanelKeyCode.leftArrow:
            model.stepCategory(by: -1)
            return .handled
        case PanelKeyCode.l, PanelKeyCode.rightArrow:
            model.stepCategory(by: 1)
            return .handled
        case PanelKeyCode.q:
            model.stepFilter(by: -1)
            return .handled
        case PanelKeyCode.e:
            model.stepFilter(by: 1)
            return .handled
        case PanelKeyCode.s:
            model.toggleSavedView()
            return .handled
        case PanelKeyCode.slash where flags.isEmpty:
            model.requestSearchFocus()
            return .focusSearch
        case PanelKeyCode.returnKey, PanelKeyCode.enter:
            if flags == .shift {
                model.pickFocusedClip()
            } else {
                model.confirmFocusedOrSelection()
            }
            return .handled
        default:
            return .passThrough
        }
    }
}
