import CoreGraphics

@main struct HoverDismissalTests {
    static func main() {
        var notch = HoverDismissal(openedAtNotch: true)
        assert(!notch.shouldClose(pointerInside: true))
        assert(notch.shouldClose(pointerInside: false))
        print("PASS: a panel opened at the notch closes as soon as the pointer leaves")

        var menu = HoverDismissal(openedAtNotch: false)
        for _ in 0..<500 {
            assert(!menu.shouldClose(pointerInside: false))
        }
        assert(!menu.pointerHasVisited)
        assert(!menu.shouldClose(pointerInside: true))
        assert(menu.pointerHasVisited)
        assert(!menu.shouldClose(pointerInside: true))
        assert(menu.shouldClose(pointerInside: false))
        print("PASS: a panel opened from the menu stays open until the pointer has visited and left")

        var dialog = HoverDismissal(openedAtNotch: true)
        assert(!dialog.shouldClose(pointerInside: true))
        assert(!dialog.shouldClose(pointerInside: false, dialogShowing: true))
        assert(!dialog.shouldClose(pointerInside: true, dialogShowing: true))
        assert(!dialog.shouldClose(pointerInside: false))
        assert(!dialog.pointerHasVisited)
        assert(!dialog.shouldClose(pointerInside: true))
        assert(dialog.shouldClose(pointerInside: false))
        print("PASS: after a dialog closes with the pointer outside, the panel waits for another visit")

        // Hotkey open with cursor outside: stays open for pure keyboard use, closes if cursor moves outside.
        let origin = CGPoint(x: 400, y: 200)
        var hotkeyOutside = HoverDismissal(openedViaHotkeyAt: origin, pointerInside: false)
        assert(!hotkeyOutside.shouldClose(pointerInside: false, mouse: origin))
        assert(!hotkeyOutside.shouldClose(pointerInside: false, mouse: CGPoint(x: 403, y: 202)))
        assert(hotkeyOutside.shouldClose(pointerInside: false, mouse: CGPoint(x: 412, y: 200)))
        print("PASS: hotkey open with cursor outside stays open while still and closes on outside movement")

        // Hotkey open with cursor inside: matches normal notch behavior (leaving closes it).
        var hotkeyInside = HoverDismissal(openedViaHotkeyAt: CGPoint(x: 700, y: 900), pointerInside: true)
        assert(!hotkeyInside.shouldClose(pointerInside: true, mouse: CGPoint(x: 705, y: 895)))
        assert(hotkeyInside.shouldClose(pointerInside: false, mouse: CGPoint(x: 705, y: 400)))
        print("PASS: hotkey open with cursor inside follows normal notch dismissal")
    }
}
