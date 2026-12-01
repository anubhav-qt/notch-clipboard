import AppKit

/// Fake interceptor so tests can fire Cmd+V deterministically without OS event taps.
@MainActor final class FakeInterceptor: PasteKeyInterceptor {
    var active = false
    private var handler: (() -> Bool)?

    func start(onCommandV: @escaping () -> Bool) -> Bool {
        active = true
        handler = onCommandV
        return true
    }

    func stop() {
        active = false
        handler = nil
    }

    func pressCommandV() -> Bool {
        guard active else { return false }
        return handler?() ?? false
    }
}

/// Simulates a target app reading the clipboard whenever synthetic Cmd+V arrives.
final class FakeKeyPoster: PasteKeyPoster {
    let board: NSPasteboard
    var pastedPNGs: [Data] = []
    var tags: [Int64] = []
    var sawTextType = false

    init(board: NSPasteboard) {
        self.board = board
    }

    func postCommandV(tag: Int64) {
        tags.append(tag)
        if board.string(forType: .string) != nil {
            sawTextType = true
        }
        if let png = board.data(forType: .png) {
            pastedPNGs.append(png)
        }
    }
}

@main struct ImageBatchAndPreviewTests {
    @MainActor static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        func png(width: Int = 2, height: Int = 2, red: CGFloat) -> Data {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            bitmap.setColor(NSColor(deviceRed: red, green: 0.1, blue: 0.2, alpha: 1), atX: 0, y: 0)
            return bitmap.representation(using: .png, properties: [:])!
        }

        let poster = FakeKeyPoster(board: board)
        let interceptor = FakeInterceptor()
        let paster = ImageBatchPaster(board: board, poster: poster, interceptor: interceptor)
        paster.settleAfterRead = 0.015
        paster.maxWaitAfterRead = 0.05
        paster.fallbackStepTimeout = 0.06
        paster.restoreDelay = 0.02

        let store = ClipboardStore(board: board, file: directory.appendingPathComponent("saved.plist"))
        let model = ClipboardModel(store: store, categorizer: nil, defaults: defaults, imageBatchPaster: paster)

        let img1 = png(red: 0.1)
        let img2 = png(red: 0.5)
        let img3 = png(red: 0.9)
        for data in [img1, img2, img3] {
            board.clearContents()
            board.setData(data, forType: .png)
            model.poll()
        }
        // Newest first in history: [img3, img2, img1]. Pick in custom order: img1, img3, img2.
        let clip3 = model.entries[0]
        let clip2 = model.entries[1]
        let clip1 = model.entries[2]

        model.toggleSelectMode()
        model.pick(clip1)
        model.pick(clip3)
        model.pick(clip2)
        model.finishSelection()

        assert(paster.isArmed && paster.armedCount == 3 && interceptor.active)
        assert(board.data(forType: .png) == img1, "Image 1 is staged immediately")

        // First Cmd+V pastes all 3 in selection order with zero extra text/spaces.
        assert(interceptor.pressCommandV(), "Cmd+V is intercepted while armed")
        while paster.isPasting {
            try await Task.sleep(for: .seconds(0.01))
        }
        assert(poster.pastedPNGs == [img1, img3, img2], "Pasted in exact pick order")
        assert(!poster.sawTextType, "No space or text is pasted between images")
        assert(poster.tags == Array(repeating: ImageBatchPaster.syntheticEventTag, count: 3))
        assert(paster.isArmed && interceptor.active, "Stays armed for repeated pastes")
        assert(board.data(forType: .png) == img1, "Image 1 is restored ready for another paste")
        assert(model.entries.count == 3, "Internal swaps never re-capture as new clips")

        // Second Cmd+V pastes all 3 again in exact order.
        poster.pastedPNGs.removeAll()
        assert(interceptor.pressCommandV())
        while paster.isPasting {
            try await Task.sleep(for: .seconds(0.01))
        }
        assert(poster.pastedPNGs == [img1, img3, img2], "Repeats cleanly on second Cmd+V")
        print("PASS: multi-image Cmd+V pastes every image in pick order fast, with no separator, and repeats")

        // When Notch Clipboard's own panel is focused, Cmd+V passes through untouched.
        poster.pastedPNGs.removeAll()
        paster.shouldIntercept = { false }
        assert(!interceptor.pressCommandV(), "Own panel focus does not trigger batch")
        assert(poster.pastedPNGs.isEmpty)
        paster.shouldIntercept = { true }

        // Copying something new disarms immediately on the very next Cmd+V even before poll() runs.
        board.clearContents()
        board.setString("fresh copy", forType: .string)
        assert(!interceptor.pressCommandV(), "New copy disarms immediately and lets Cmd+V through")
        assert(!paster.isArmed && !interceptor.active)
        print("PASS: own panel focus passes through, and copying anything new disarms immediately")

        // Single image selection does NOT arm the batch paster.
        model.toggleSelectMode()
        model.pick(clip2)
        model.finishSelection()
        assert(!paster.isArmed && !interceptor.active)
        assert(board.data(forType: .png) == img2)

        // Direct clipboardChangedExternally() disarms when clipboard changed externally, and ignores matching changeCount.
        model.toggleSelectMode()
        model.pick(clip1)
        model.pick(clip2)
        model.finishSelection()
        assert(paster.isArmed)
        paster.clipboardChangedExternally()
        assert(paster.isArmed, "Matching changeCount keeps the batch armed")
        board.clearContents()
        board.setString("external before poll", forType: .string)
        paster.clipboardChangedExternally()
        assert(!paster.isArmed && !interceptor.active, "External changeCount immediately disarms")

        // Arm again and verify poll() on external copy disarms too.
        model.toggleSelectMode()
        model.pick(clip1)
        model.pick(clip2)
        model.finishSelection()
        assert(paster.isArmed)
        board.clearContents()
        board.setString("copied elsewhere", forType: .string)
        model.poll()
        assert(!paster.isArmed && !interceptor.active)
        print("PASS: single image skips batching and external copy detected by poll disarms batch")

        // Hover preview and expanded preview layout invariants.
        let panel = CGSize(width: 560, height: 440)
        let notchHeight: CGFloat = 32
        let safeTop = ImagePreviewLayout.safeTop(notchHeight: notchHeight)
        let sizes = [
            CGSize(width: 1920, height: 1080),
            CGSize(width: 600, height: 1400),
            CGSize(width: 400, height: 400),
            CGSize(width: 24, height: 24),
            CGSize(width: 3000, height: 200)
        ]
        let cursors = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 40, y: 120),
            CGPoint(x: 550, y: 120),
            CGPoint(x: 550, y: 435),
            CGPoint(x: 30, y: 435),
            CGPoint(x: 280, y: 220)
        ]
        for size in sizes {
            let expanded = ImagePreviewLayout.expandedFrame(imageSize: size, panelSize: panel, notchHeight: notchHeight)
            assert(expanded.minX >= ImagePreviewLayout.expandedHorizontalPadding - 1)
            assert(expanded.maxX <= panel.width - ImagePreviewLayout.expandedHorizontalPadding + 1)
            assert(expanded.minY >= safeTop)
            assert(expanded.maxY <= panel.height - ImagePreviewLayout.expandedBottomPadding + 1)

            for cursor in cursors {
                let hover = ImagePreviewLayout.hoverFrame(imageSize: size, cursor: cursor, panelSize: panel, notchHeight: notchHeight)
                assert(hover.minX >= ImagePreviewLayout.panelMargin, "Hover left out of bounds: \(hover)")
                assert(hover.maxX <= panel.width - ImagePreviewLayout.panelMargin + 1, "Hover right out of bounds: \(hover)")
                assert(hover.minY >= safeTop, "Hover crossed notch safe top: \(hover)")
                assert(hover.maxY <= panel.height - ImagePreviewLayout.panelMargin + 1, "Hover bottom out of bounds: \(hover)")
                // Expanded preview must always be bigger than the hover preview.
                assert(expanded.width > hover.width || expanded.height > hover.height,
                       "Expanded \(expanded.size) should be larger than hover \(hover.size)")
            }
        }
        // Cursor on the far right flips hover preview to the left of the cursor.
        let rightHover = ImagePreviewLayout.hoverFrame(
            imageSize: CGSize(width: 800, height: 600),
            cursor: CGPoint(x: 500, y: 220),
            panelSize: panel,
            notchHeight: notchHeight
        )
        assert(rightHover.maxX <= 500, "Near right edge, hover flips left of cursor: \(rightHover)")

        // Clicking thumbnail removes hover preview instantly and expands from the thumbnail rect.
        let thumbRect = CGRect(x: 30, y: 150, width: 42, height: 42)
        model.updateHoveredImage(clipID: clip1.id, cursor: CGPoint(x: 50, y: 170))
        assert(model.hoveredImage?.clipID == clip1.id)
        model.expandImage(clipID: clip1.id, sourceRect: thumbRect)
        assert(model.hoveredImage == nil, "Hover preview disappears immediately on click")
        assert(model.expandedImage == ExpandedImagePreview(clipID: clip1.id, sourceRect: thumbRect))
        assert(!model.isImageExpanded, "Starts at small thumbnail frame before animating big")
        model.updateHoveredImage(clipID: clip2.id, cursor: CGPoint(x: 50, y: 220))
        assert(model.hoveredImage == nil, "Hover does not open while an image is expanded")
        model.collapseExpandedImage(animated: false)
        assert(model.expandedImage == nil)
        print("PASS: hover and expanded previews stay inside the panel, expand bigger than hover, and clear hover instantly on click")

        model.shutdown()
    }
}
