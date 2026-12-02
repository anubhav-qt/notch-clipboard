import AppKit
import UniformTypeIdentifiers

private final class FakeTextRecognizer: ImageTextRecognizer, @unchecked Sendable {
    var answers: [String?] = []
    var calls = 0

    func recognizeText(in image: CGImage) async -> String? {
        await MainActor.run {
            calls += 1
            if answers.isEmpty {
                return nil
            }
            return answers.removeFirst()
        }
    }
}

private final class StubCategorizer: ClipCategorizer {
    var isAvailable: Bool { true }
    var canSeeImages: Bool { false }

    func classifyText(for prompt: String, instructions: String, contentTypes: [String], categories: [String]) async throws -> TextAnswer {
        TextAnswer(contentTypeName: "Text", categoryName: categories.first ?? "Work")
    }

    func describeImage(_ image: CGImage, instructions: String, names: [String]) async throws -> ImageAnswer {
        ImageAnswer(title: "Screenshot", categoryName: names.first ?? "Work")
    }
}

private final class SpyPasteKeyPoster: PasteKeyPoster {
    var postedTags: [Int64] = []

    func postCommandV(tag: Int64) {
        postedTags.append(tag)
    }
}

@MainActor private final class SpyPasteKeyInterceptor: PasteKeyInterceptor {
    var isRunning = false
    var onCommandV: (() -> Bool)?

    func start(onCommandV: @escaping () -> Bool) -> Bool {
        isRunning = true
        self.onCommandV = onCommandV
        return true
    }

    func stop() {
        isRunning = false
        onCommandV = nil
    }
}

@main struct KeyboardAndFeatureTests {
    @MainActor static func main() async throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        try await testVisionOCREndToEnd(base: base)
        try await testOCRPersistenceAndEmptyFallback(base: base)
        try testSingleClipDelete(base: base)
        try await testAutoPasteSettingAndBatchTrigger(base: base)
        try await testDragProviders(base: base)
        try testKeyboardNavigation(base: base)
        try testHiddenEyeLabelsAndCatImage(base: base)
    }

    private static func makeTextScreenshotPNG(_ text: String) -> Data {
        let size = NSSize(width: 480, height: 140)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 44, weight: .bold),
            .foregroundColor: NSColor.black
        ]
        (text as NSString).draw(at: NSPoint(x: 28, y: 44), withAttributes: attrs)
        image.unlockFocus()
        let tiff = image.tiffRepresentation!
        let rep = NSBitmapImageRep(data: tiff)!
        return rep.representation(using: .png, properties: [:])!
    }

    private static func makeSolidPNG(red: CGFloat) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<32 {
            for y in 0..<32 {
                rep.setColor(NSColor(deviceRed: red, green: 0.3, blue: 0.4, alpha: 1), atX: x, y: y)
            }
        }
        return rep.representation(using: .png, properties: [:])!
    }

    @MainActor private static func waitUntil(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    @MainActor private static func testVisionOCREndToEnd(base: URL) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = ClipboardStore(board: board, file: base.appendingPathComponent("ocr-real.plist"))
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let model = ClipboardModel(store: store, categorizer: nil, defaults: defaults, textRecognizer: VisionTextRecognizer())
        defer { model.shutdown() }

        let png = makeTextScreenshotPNG("INVOICE 90210")
        board.clearContents()
        board.setData(png, forType: .png)
        model.poll()
        assert(model.entries.count == 1)

        let recognized = await waitUntil(timeout: 8) {
            store.entries.first?.recognizedText != nil
        }
        assert(recognized, "Vision OCR should finish reading screenshot text")
        let ocrText = store.entries.first?.recognizedText ?? ""
        assert(ocrText.localizedCaseInsensitiveContains("INVOICE") && ocrText.contains("90210"),
               "Expected Vision OCR to read INVOICE 90210, got: \(ocrText)")

        model.query = "90210"
        assert(model.entries.count == 1, "Search should match words read inside screenshot")
        model.query = "unrelated-xyz"
        assert(model.entries.isEmpty, "Non-matching query should exclude screenshot")
        print("PASS: built-in macOS Vision OCR reads text in screenshots for search")
    }

    @MainActor private static func testOCRPersistenceAndEmptyFallback(base: URL) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let file = base.appendingPathComponent("ocr-saved.plist")
        let store = ClipboardStore(board: board, file: file)
        let fake = FakeTextRecognizer()
        fake.answers = ["Order Confirmation 4481", nil]
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let model = ClipboardModel(store: store, categorizer: nil, defaults: defaults, textRecognizer: fake)

        // Copy first image -> gets OCR text and save it.
        board.clearContents()
        board.setData(makeSolidPNG(red: 0.2), forType: .png)
        model.poll()
        let firstDone = await waitUntil { store.entries.first?.recognizedText != nil }
        assert(firstDone && store.entries[0].recognizedText == "Order Confirmation 4481")
        model.toggleSaved(model.entries[0])

        // Copy second image -> OCR returns nil, stored as empty string so it won't retry forever.
        board.clearContents()
        board.setData(makeSolidPNG(red: 0.8), forType: .png)
        model.poll()
        let secondDone = await waitUntil { store.entries.first?.recognizedText == "" }
        assert(secondDone && fake.calls == 2)
        model.recognizeNextImage()
        assert(model.ocrTask == nil && fake.calls == 2, "Images already processed should not re-run OCR")
        model.shutdown()

        // Reload saved.plist -> saved OCR text persists without running OCR again.
        let reloadedStore = ClipboardStore(board: board, file: file)
        let fake2 = FakeTextRecognizer()
        let reloadedModel = ClipboardModel(store: reloadedStore, categorizer: nil, defaults: defaults, textRecognizer: fake2)
        defer { reloadedModel.shutdown() }
        assert(reloadedStore.savedEntries.count == 1)
        assert(reloadedStore.savedEntries[0].recognizedText == "Order Confirmation 4481")
        assert(fake2.calls == 0, "Persisted OCR text should skip re-running OCR on restart")
        reloadedModel.showsSavedOnly = true
        reloadedModel.query = "4481"
        assert(reloadedModel.entries.count == 1)
        print("PASS: OCR text persists for saved images and empty images do not loop")
    }

    @MainActor private static func testSingleClipDelete(base: URL) throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = ClipboardStore(board: board, file: base.appendingPathComponent("delete.plist"))
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let model = ClipboardModel(store: store, categorizer: nil, defaults: defaults, textRecognizer: nil)
        defer { model.shutdown() }

        for word in ["one", "two", "three"] {
            board.clearContents()
            board.setString(word, forType: .string)
            model.poll()
        }
        // Order: three, two, one
        model.focusFirstEntry()
        assert(model.entries.map(\.title) == ["three", "two", "one"])
        assert(model.focusedClipID == model.entries[0].id)

        // Deleting unsaved clip removes immediately and advances focus cleanly to neighbor.
        model.delete(model.entries[0])
        assert(model.entries.map(\.title) == ["two", "one"])
        assert(model.focusedClipID == model.entries[0].id, "Focus should move to next entry after delete")

        // Deleting a saved clip asks confirmation once per session.
        let twoClip = model.entries[0]
        model.toggleSaved(twoClip)
        assert(store.isSaved(id: twoClip.id))
        model.delete(twoClip)
        assert(model.isConfirmingSavedRemoval && store.isSaved(id: twoClip.id) && model.entries.count == 2)
        model.finishSavedRemoval(remove: false)
        assert(!model.isConfirmingSavedRemoval && store.isSaved(id: twoClip.id) && model.entries.count == 2)

        model.delete(twoClip)
        model.skipPendingRemovalConfirmation = true
        model.finishSavedRemoval(remove: true)
        assert(!store.isSaved(id: twoClip.id) && model.entries.map(\.title) == ["one"])

        // With skip checked, deleting another saved clip removes it right away without asking.
        let oneClip = model.entries[0]
        model.toggleSaved(oneClip)
        model.delete(oneClip)
        assert(!model.isConfirmingSavedRemoval && model.entries.isEmpty && store.savedEntries.isEmpty)
        print("PASS: single-clip delete removes unsaved clips immediately and confirms saved clips")
    }

    @MainActor private static func testAutoPasteSettingAndBatchTrigger(base: URL) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let poster = SpyPasteKeyPoster()
        let interceptor = SpyPasteKeyInterceptor()
        let paster = ImageBatchPaster(board: board, poster: poster, interceptor: interceptor)
        paster.settleAfterRead = 0.005
        paster.maxWaitAfterRead = 0.02
        paster.fallbackStepTimeout = 0.02
        paster.restoreDelay = 0.005

        let store = ClipboardStore(board: board, file: base.appendingPathComponent("autopaste.plist"))
        let model = ClipboardModel(store: store, categorizer: nil, defaults: defaults, imageBatchPaster: paster, textRecognizer: nil)
        defer { model.shutdown() }

        // Auto-paste defaults off and persists in UserDefaults.
        assert(!model.autoPaste)
        model.autoPaste = true
        assert(defaults.bool(forKey: ClipboardModel.autoPasteKey))
        let reloaded = ClipboardModel(store: store, categorizer: nil, defaults: defaults, textRecognizer: nil)
        assert(reloaded.autoPaste)
        reloaded.shutdown()

        // Single paste posts one tagged synthetic Cmd+V.
        paster.postSinglePaste()
        assert(poster.postedTags == [ImageBatchPaster.syntheticEventTag])

        // Multi-image batch paste immediately runs all selected images and stays armed for repeats.
        let img1 = makeSolidPNG(red: 0.1)
        let img2 = makeSolidPNG(red: 0.9)
        board.clearContents(); board.setData(img1, forType: .png); model.poll()
        board.clearContents(); board.setData(img2, forType: .png); model.poll()
        model.toggleSelectMode()
        model.pick(model.entries[0])
        model.pick(model.entries[1])
        model.finishSelection()
        assert(paster.isArmed && paster.armedCount == 2)

        poster.postedTags.removeAll()
        assert(paster.pasteArmedBatchNow())
        let done = await waitUntil { !paster.isPasting && poster.postedTags.count == 2 }
        assert(done, "Auto-paste should send Cmd+V for both armed images")
        assert(paster.isArmed, "Batch stays armed so manual Cmd+V can repeat until something new is copied")

        // If something new is copied before auto-paste fires, pasteArmedBatchNow must disarm and skip pasting.
        board.clearContents(); board.setString("external copy", forType: .string)
        assert(!paster.pasteArmedBatchNow() && !paster.isArmed)

        // Shift-click multi-select finishing via Return or Done respects Auto-paste (paste if on, copy-only if off).
        board.clearContents(); board.setString("piece-a", forType: .string); model.poll()
        board.clearContents(); board.setString("piece-b", forType: .string); model.poll()
        let pieceA = model.entries.first { $0.title == "piece-a" }!
        let pieceB = model.entries.first { $0.title == "piece-b" }!
        model.selected = {
            guard model.autoPaste else { return }
            if model.imageBatchPaster.isArmed {
                _ = model.imageBatchPaster.pasteArmedBatchNow()
            } else {
                model.imageBatchPaster.postSinglePaste()
            }
        }
        model.autoPaste = false
        poster.postedTags.removeAll()
        model.handleRowClick(pieceB, shiftHeld: true)
        model.handleRowClick(pieceA, shiftHeld: true)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.returnKey, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(!model.isSelecting && board.string(forType: .string) == "piece-b\npiece-a")
        assert(poster.postedTags.isEmpty, "With Auto-paste off, finishing Shift-click selection copies without pasting")

        model.autoPaste = true
        model.handleRowClick(pieceA, shiftHeld: true)
        model.handleRowClick(pieceB, shiftHeld: true)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.enter, modifiers: [.numericPad], isEditingText: false, model: model) == .handled)
        assert(!model.isSelecting && board.string(forType: .string) == "piece-a\npiece-b")
        assert(poster.postedTags == [ImageBatchPaster.syntheticEventTag], "With Auto-paste on, finishing Shift-click text selection pastes")

        // Same with Shift-click selecting multiple images and clicking Done (finishSelection).
        let imageClips = model.entries.filter { $0.kind == "Image" }
        assert(imageClips.count >= 2)
        poster.postedTags.removeAll()
        model.autoPaste = false
        model.handleRowClick(imageClips[0], shiftHeld: true)
        model.handleRowClick(imageClips[1], shiftHeld: true)
        model.finishSelection()
        assert(!model.isSelecting && paster.isArmed && poster.postedTags.isEmpty, "Auto-paste off arms images without pasting")

        model.autoPaste = true
        model.handleRowClick(imageClips[0], shiftHeld: true)
        model.handleRowClick(imageClips[1], shiftHeld: true)
        model.finishSelection()
        let batchPasted = await waitUntil { !paster.isPasting && poster.postedTags.count == 2 }
        assert(batchPasted, "Auto-paste on pastes all Shift-clicked images on Done")
        model.selected = nil
        print("PASS: Auto-paste defaults off, persists, posts single Cmd+V, and triggers multi-image batch")
    }

    @MainActor private static func testDragProviders(base: URL) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = ClipboardStore(board: board, file: base.appendingPathComponent("drag.plist"),
                                   imageFolder: base.appendingPathComponent("img-files"))
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let model = ClipboardModel(store: store, categorizer: nil, defaults: defaults, textRecognizer: nil)
        defer { model.shutdown() }

        // Text drag provider.
        board.clearContents(); board.setString("Hello drag", forType: .string); model.poll()
        let textProvider = model.itemProvider(for: model.entries[0])!
        assert(textProvider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier))

        // URL drag provider.
        let linkItem = NSPasteboardItem()
        linkItem.setString("https://apple.com", forType: .URL)
        linkItem.setString("https://apple.com", forType: .string)
        board.clearContents(); board.writeObjects([linkItem]); model.poll()
        let urlProvider = model.itemProvider(for: model.entries[0])!
        assert(urlProvider.hasItemConformingToTypeIdentifier(UTType.url.identifier))
        assert(urlProvider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier))

        // Image drag provider offers both PNG file and PNG data.
        board.clearContents(); board.setData(makeSolidPNG(red: 0.5), forType: .png); model.poll()
        let imgProvider = model.itemProvider(for: model.entries[0])!
        assert(imgProvider.hasItemConformingToTypeIdentifier(UTType.png.identifier))
        let draggedURL: URL? = await withCheckedContinuation { continuation in
            imgProvider.loadFileRepresentation(forTypeIdentifier: UTType.png.identifier) { url, _ in
                continuation.resume(returning: url)
            }
        }
        assert(draggedURL != nil && draggedURL!.pathExtension == "png")
        print("PASS: Drag providers supply text, URLs, and PNG image files cleanly")
    }

    @MainActor private static func testKeyboardNavigation(base: URL) throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = ClipboardStore(board: board, file: base.appendingPathComponent("keys.plist"))
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let model = ClipboardModel(store: store, categorizer: StubCategorizer(), defaults: defaults, textRecognizer: nil)
        defer { model.shutdown() }

        // Add 4th category so More exists and j/l traverse all categories including More.
        var draft = CategoryDraft(model.categoryList)
        let travelID = draft.add()!
        draft.rename(id: travelID, to: "Travel")
        model.categoryDraft = draft
        model.saveCategoryDraft()

        for text in ["first", "second", "third"] {
            board.clearContents(); board.setString(text, forType: .string); model.poll()
        }
        // Order: third, second, first
        for entry in store.entries {
            store.setCategory("work", contentType: .text, manual: true, id: entry.id)
        }
        model.reload()

        var selectedCount = 0
        model.selected = { selectedCount += 1 }
        model.focusFirstEntry()
        assert(model.focusedClip?.title == "third")

        // k / Down move down, i / Up move up (including real macOS arrow-key flags .numericPad + .function).
        let arrowFlags: NSEvent.ModifierFlags = [.numericPad, .function]
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.k, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.focusedClip?.title == "second")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.downArrow, modifiers: arrowFlags, isEditingText: false, model: model) == .handled)
        assert(model.focusedClip?.title == "first")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.i, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.focusedClip?.title == "second")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.upArrow, modifiers: arrowFlags, isEditingText: false, model: model) == .handled)
        assert(model.focusedClip?.title == "third")

        // q / e switch top-left filters (All, Text, URLs, Numbers, Images).
        assert(model.filter == .all)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.e, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.filter == .text)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.e, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.filter == .urls)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.q, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.filter == .text)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.q, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.filter == .all)

        // l / Right and j / Left switch Work/Personal/Creative/Travel category tabs.
        assert(model.categoryID == nil)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.l, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.categoryID == "work")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.rightArrow, modifiers: arrowFlags, isEditingText: false, model: model) == .handled)
        assert(model.categoryID == "personal")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.l, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.categoryID == "creative")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.l, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.categoryID == travelID)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.leftArrow, modifiers: arrowFlags, isEditingText: false, model: model) == .handled)
        assert(model.categoryID == "creative")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.j, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.categoryID == "personal")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.j, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.categoryID == "work")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.j, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.categoryID == nil)

        // Option+s saves focused clip; s toggles Saved view.
        assert(!model.showsSavedOnly && !model.focusedClip!.isSaved)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.s, modifiers: [.option], isEditingText: false, model: model) == .handled)
        assert(model.focusedClip!.isSaved && !model.showsSavedOnly)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.s, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.showsSavedOnly && model.entries.map(\.title) == ["third"])
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.s, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(!model.showsSavedOnly && model.entries.count == 3)

        // Option+d deletes focused unsaved clip.
        _ = PanelKeyHandler.handle(keyCode: PanelKeyCode.k, modifiers: [], isEditingText: false, model: model)
        assert(model.focusedClip?.title == "second")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.d, modifiers: [.option], isEditingText: false, model: model) == .handled)
        assert(model.entries.map(\.title) == ["third", "first"])
        assert(model.focusedClip?.title == "first")

        // / focuses Search; letters pass through while editing Search; Esc blurs Search, second Esc closes panel.
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.slash, modifiers: [], isEditingText: false, model: model) == .focusSearch)
        assert(model.isSearchFocused)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.k, modifiers: [], isEditingText: true, model: model) == .passThrough)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.s, modifiers: [], isEditingText: true, model: model) == .passThrough)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.upArrow, modifiers: arrowFlags, isEditingText: true, model: model) == .handled)
        assert(model.focusedClip?.title == "third")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.escape, modifiers: [], isEditingText: true, model: model) == .blurSearch)
        assert(!model.isSearchFocused)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.escape, modifiers: [], isEditingText: false, model: model) == .closePanel)

        // Return copies focused clip and triggers selected callback.
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.returnKey, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(board.string(forType: .string) == "third" && selectedCount == 1)

        // Shift+Return enters Select mode; keeping Shift held still moves with k/i/arrows and picks more.
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.returnKey, modifiers: [.shift], isEditingText: false, model: model) == .handled)
        assert(model.isSelecting && model.selection?.ids.count == 1)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.k, modifiers: [.shift], isEditingText: false, model: model) == .handled)
        assert(model.focusedClip?.title == "first")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.upArrow, modifiers: [.shift, .numericPad, .function], isEditingText: false, model: model) == .handled)
        assert(model.focusedClip?.title == "third")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.downArrow, modifiers: [.shift, .numericPad, .function], isEditingText: false, model: model) == .handled)
        assert(model.focusedClip?.title == "first")
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.returnKey, modifiers: [.shift], isEditingText: false, model: model) == .handled)
        assert(model.selection?.ids.count == 2)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.returnKey, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(!model.isSelecting && board.string(forType: .string) == "third\nfirst" && selectedCount == 2)

        // Shift-click multi-select with mouse only (no keyboard focus) finishes on both Return and numpad Enter.
        model.panelClosed()
        assert(model.focusedClipID == nil)
        model.handleRowClick(model.entries[1], shiftHeld: true)
        model.handleRowClick(model.entries[0], shiftHeld: true)
        assert(model.isSelecting && model.selection?.ids == [model.entries[1].id, model.entries[0].id])
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.enter, modifiers: [.numericPad], isEditingText: false, model: model) == .handled)
        assert(!model.isSelecting && board.string(forType: .string) == "first\nthird" && selectedCount == 3)

        // Shift-click while Search is focused also finishes on Return or Enter.
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.slash, modifiers: [], isEditingText: false, model: model) == .focusSearch)
        model.handleRowClick(model.entries[0], shiftHeld: true)
        model.handleRowClick(model.entries[1], shiftHeld: true)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.returnKey, modifiers: [], isEditingText: true, model: model) == .handled)
        assert(!model.isSelecting && board.string(forType: .string) == "third\nfirst" && selectedCount == 4)

        // Unpicking all items and pressing Return keeps Select mode open without copying.
        model.handleRowClick(model.entries[0], shiftHeld: true)
        model.handleRowClick(model.entries[0], shiftHeld: true)
        assert(model.isSelecting && model.selection?.ids.isEmpty == true)
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.returnKey, modifiers: [], isEditingText: false, model: model) == .handled)
        assert(model.isSelecting && selectedCount == 4)
        model.cancelSelection()
        print("PASS: keyboard nav handles i/k/j/l, arrows, q/e, s, Option+s, Option+d, /, Shift+Return, Shift-click + Return/Enter, and Esc")
    }

    @MainActor private static func testHiddenEyeLabelsAndCatImage(base: URL) throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let file = base.appendingPathComponent("hidden.plist")
        let store = ClipboardStore(board: board, file: file)
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let model = ClipboardModel(store: store, categorizer: nil, defaults: defaults, textRecognizer: nil)

        // 1. Text clip (password): eye opens modal, empty label rejected, valid label hides text while keeping clipboard secret.
        let secret = "s3cr3t-P@ss-9988"
        board.clearContents(); board.setString(secret, forType: .string); model.poll()
        let textClip = model.entries[0]
        assert(!textClip.isHidden && textClip.title == secret)

        model.toggleHidden(textClip)
        assert(model.isLabelingHiddenClip && model.hideLabelClipID == textClip.id)
        // Escape cancels modal without hiding.
        assert(PanelKeyHandler.handle(keyCode: PanelKeyCode.escape, modifiers: [], isEditingText: true, model: model) == .handled)
        assert(!model.isLabelingHiddenClip && !model.entries[0].isHidden)

        model.toggleHidden(textClip)
        assert(model.confirmHide(label: "   ", for: textClip.id) != nil && model.isLabelingHiddenClip)
        assert(model.confirmHide(label: "Bank Password", for: textClip.id) == nil)
        assert(!model.isLabelingHiddenClip && model.entries[0].isHidden && model.entries[0].title == "Bank Password")

        // Copying hidden text restores the REAL secret, not the label.
        board.clearContents(); board.setString("other", forType: .string)
        model.choose(model.entries[0])
        assert(board.string(forType: .string) == secret, "Copying hidden clip must copy original secret")

        // Search matches label, NOT the hidden secret text.
        model.query = "s3cr3t"
        assert(model.entries.isEmpty, "Search must not expose hidden secret text")
        model.query = "Bank"
        assert(model.entries.count == 1 && model.entries[0].title == "Bank Password")
        model.query = ""

        // Save hidden text clip and verify hidden label persists across restart.
        model.toggleSaved(model.entries[0])

        // 2. Image clip: hiding replaces thumbnail with cat image, disables hover/expand, keeps real image on copy.
        let realPNG = makeSolidPNG(red: 0.9)
        board.clearContents(); board.setData(realPNG, forType: .png); model.poll()
        let imgClip = model.entries[0]
        store.setRecognizedText("SECRET PIN 7744", id: imgClip.id)
        assert(!imgClip.isHidden)
        assert(HiddenImageAsset.thumbnail != nil, "Bundled hidden-cat.jpg must load")

        model.toggleHidden(imgClip)
        assert(model.confirmHide(label: "ID Card", for: imgClip.id) == nil)
        let hiddenImg = model.entries[0]
        assert(hiddenImg.isHidden && hiddenImg.title == "ID Card")
        assert(model.thumbnail(hiddenImg) === HiddenImageAsset.thumbnail, "Hidden image must use cat thumbnail")
        assert(model.previewImage(id: hiddenImg.id) == nil, "Hidden image must not return preview image")
        model.updateHoveredImage(clipID: hiddenImg.id, cursor: CGPoint(x: 40, y: 120))
        assert(model.hoveredImage == nil, "Hidden image must block hover preview")
        model.expandImage(clipID: hiddenImg.id, sourceRect: CGRect(x: 20, y: 100, width: 42, height: 42))
        assert(model.expandedImage == nil, "Hidden image must block expand preview")

        // Search must not match hidden image's OCR text, only its label.
        model.query = "7744"
        assert(model.entries.isEmpty, "Search must not match hidden image OCR text")
        model.query = "ID Card"
        assert(model.entries.count == 1)
        model.query = ""

        // Copying hidden image still restores the ORIGINAL PNG bytes.
        board.clearContents(); board.setString("reset", forType: .string)
        model.choose(hiddenImg)
        assert(board.data(forType: .png) == realPNG, "Copying hidden image must copy original image")

        // Clicking closed eye reveals original image and text again.
        model.toggleHidden(hiddenImg)
        assert(!model.entries[0].isHidden && model.thumbnail(model.entries[0]) !== HiddenImageAsset.thumbnail)
        model.shutdown()

        // Reload saved.plist -> saved hidden text keeps its label.
        let reloadedStore = ClipboardStore(board: board, file: file)
        let reloadedModel = ClipboardModel(store: reloadedStore, categorizer: nil, defaults: defaults, textRecognizer: nil)
        defer { reloadedModel.shutdown() }
        reloadedModel.showsSavedOnly = true
        assert(reloadedModel.entries.count == 1 && reloadedModel.entries[0].isHidden && reloadedModel.entries[0].title == "Bank Password")
        print("PASS: eye button hides text and images behind labels and cat photo while copying real content")
    }
}
