import CoreGraphics

/// Decides when the pointer should close the open panel.
/// Opened at the notch: the pointer starts inside, so leaving closes it.
/// Opened from the menu: the pointer starts far away, so wait until it has visited once.
/// Opened via hotkey: if the pointer starts inside, act like notch open; if outside,
/// moving the cursor outside closes it (ignoring tiny sensor jitter) so keyboard use stays undisturbed.
/// After a dialog: the pointer may have wandered off, so wait for another visit.
struct HoverDismissal {
    static let hotkeyMoveThreshold: CGFloat = 6

    private(set) var pointerHasVisited: Bool
    private var hotkeyOutsideOrigin: CGPoint?

    init(openedAtNotch: Bool) {
        pointerHasVisited = openedAtNotch
        hotkeyOutsideOrigin = nil
    }

    init(openedViaHotkeyAt origin: CGPoint, pointerInside: Bool) {
        if pointerInside {
            pointerHasVisited = true
            hotkeyOutsideOrigin = nil
        } else {
            pointerHasVisited = false
            hotkeyOutsideOrigin = origin
        }
    }

    mutating func shouldClose(pointerInside: Bool, dialogShowing: Bool = false, mouse: CGPoint? = nil) -> Bool {
        if dialogShowing {
            pointerHasVisited = false
            hotkeyOutsideOrigin = nil
            return false
        }
        if pointerInside {
            pointerHasVisited = true
            hotkeyOutsideOrigin = nil
            return false
        }
        if let origin = hotkeyOutsideOrigin, let mouse {
            let moved = hypot(mouse.x - origin.x, mouse.y - origin.y)
            if moved > Self.hotkeyMoveThreshold {
                return true
            }
            return false
        }
        return pointerHasVisited
    }
}
