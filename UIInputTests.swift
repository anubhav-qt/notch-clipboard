import AppKit
import SwiftUI

/// Sorts by the first word, so the top-left filters and category tabs have something to filter.
final class WordCategorizer: ClipCategorizer {
    var isAvailable = true
    var canSeeImages = false
    func classifyText(for prompt: String, instructions: String, contentTypes: [String], categories: [String]) async throws -> TextAnswer {
        var type = "Text"
        if prompt.contains("https://") {
            type = "URLs"
        } else if prompt.contains("482910") {
            type = "Numbers"
        }
        if prompt.contains("alpha") {
            return TextAnswer(contentTypeName: type, categoryName: "Work")
        }
        if prompt.contains("beta") {
            return TextAnswer(contentTypeName: type, categoryName: "Personal")
        }
        return TextAnswer(contentTypeName: type, categoryName: "Creative")
    }
    func describeImage(_ image: CGImage, instructions: String, names: [String]) async throws -> ImageAnswer {
        ImageAnswer(title: "Test picture", categoryName: "Creative")
    }
}

/// A test copy of the panel on a private clipboard, driven with native mouse and keyboard events.
@MainActor final class Harness {
    let app = NSApplication.shared
    let output: URL
    let board = NSPasteboard.withUniqueName()
    let store: ClipboardStore
    let defaults: UserDefaults
    let model: ClipboardModel
    let panel: NotchPanel
    let host: HostingView
    let screenTop = NSScreen.screens.first!.frame.maxY
    var selections = 0
    var quits = 0
    private var keyMonitor: Any?

    init(output: URL, directory: URL, defaultsSuite: String) {
        self.output = output
        store = ClipboardStore(board: board, file: directory.appendingPathComponent("saved.plist"))
        for text in ["alpha", "beta 👋🏽", "gamma <tag> \"q\" 100%"] {
            board.clearContents()
            board.setString(text, forType: .string)
            assert(store.poll())
        }
        defaults = UserDefaults(suiteName: defaultsSuite)!
        model = ClipboardModel(store: store, categorizer: WordCategorizer(), defaults: defaults)
        panel = NotchPanel(contentRect: NSRect(x: 300, y: 300, width: 560, height: 440),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        host = HostingView(rootView: HistoryView(model: model))
        host.rootView = HistoryView(model: model) { [weak self] in self?.quits += 1 }
        panel.contentView = host
        panel.makeKeyAndOrderFront(nil)
        model.selected = { [weak self] in self?.selections += 1 }
        // Same as the app delegate: the confirmation takes keyboard focus away from search.
        model.removalRequested = { [weak self] in
            self?.panel.makeKey()
            self?.panel.makeFirstResponder(nil)
        }
        // Mirror AppDelegate.handleKeyDown so Return/Enter and panel shortcuts are exercised end-to-end.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if NSApp.modalWindow != nil || self.panel.attachedSheet != nil {
                return event
            }
            let isEditingText = self.panel.firstResponder is NSTextView
            let outcome = PanelKeyHandler.handle(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                isEditingText: isEditingText,
                model: self.model
            )
            switch outcome {
            case .passThrough, .closePanel:
                return event
            case .handled:
                return nil
            case .focusSearch:
                self.panel.makeKey()
                return nil
            case .blurSearch:
                self.panel.makeFirstResponder(nil)
                return nil
            }
        }
    }

    func tearDown() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    func pump(_ seconds: TimeInterval = 0.12) {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while Date() < deadline {
            if let event = app.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
                app.sendEvent(event)
            }
            app.updateWindows()
        }
        host.layoutSubtreeIfNeeded()
    }

    /// x from the panel's left edge, y from the panel's top edge.
    func screenPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: panel.frame.minX + x, y: screenTop - panel.frame.maxY + y)
    }

    func click(_ x: CGFloat, _ y: CGFloat, count: Int = 1, flags: CGEventFlags = [], settle: TimeInterval = 0.12) {
        let point = screenPoint(x, y)
        CGWarpMouseCursorPosition(point)
        // A real pointer moves before it clicks; some views only update what is under it on a move.
        let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
        move?.flags = flags
        move?.post(tap: .cghidEventTap)
        pump(0.02)
        for clickNumber in 1...count {
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
                event?.flags = flags
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(clickNumber))
                event?.post(tap: .cghidEventTap)
            }
        }
        pump(settle)
    }

    func tap(_ point: CGPoint, count: Int = 1, flags: CGEventFlags = [], settle: TimeInterval = 0.12) {
        click(point.x, point.y, count: count, flags: flags, settle: settle)
    }

    /// Press, move in small steps, release. Panel coordinates.
    func drag(from start: CGPoint, to end: CGPoint, steps: Int = 12) {
        let from = screenPoint(start.x, start.y)
        let to = screenPoint(end.x, end.y)
        CGWarpMouseCursorPosition(from)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: from, mouseButton: .left)?.post(tap: .cghidEventTap)
        pump(0.05)
        for step in 1...steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: from.x + (to.x - from.x) * fraction, y: from.y + (to.y - from.y) * fraction)
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            pump(0.03)
        }
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: to, mouseButton: .left)?.post(tap: .cghidEventTap)
        pump()
    }

    func type(_ text: String) {
        let units = Array(text.utf16)
        var index = 0
        while index < units.count {
            let chunk = Array(units[index..<min(index + 16, units.count)])
            for keyDown in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: keyDown)
                event?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                event?.post(tap: .cghidEventTap)
            }
            index += 16
            pump(0.01)
        }
        pump()
    }

    func press(_ key: CGKeyCode, flags: CGEventFlags = [], times: Int = 1) {
        for _ in 0..<times {
            for keyDown in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: keyDown)
                event?.flags = flags
                event?.post(tap: .cghidEventTap)
            }
            pump(0.01)
        }
        pump()
    }

    func snapshot(_ name: String) throws {
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("\(name).png"))
    }

    /// The panel as the screen shows it. Returns nil when Screen Recording permission is unavailable.
    func screenImage() throws -> NSBitmapImageRep? {
        pump(0.2)
        let file = output.appendingPathComponent("screen.png")
        try? FileManager.default.removeItem(at: file)
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", String(panel.windowNumber), file.path]
        try capture.run()
        capture.waitUntilExit()
        guard capture.terminationStatus == 0, let data = try? Data(contentsOf: file) else {
            return nil
        }
        return NSBitmapImageRep(data: data)
    }

    /// Every hoverable control, as panel-relative rectangles with y measured from the top.
    /// SwiftUI builds no accessibility tree without a screen reader, so the hover views mark the controls.
    func controls() -> [CGRect] {
        var rects: [CGRect] = []
        for view in Self.allSubviews(of: host) {
            guard let hover = view as? HoverTrackingView, !hover.isHiddenOrHasHiddenAncestor else { continue }
            // Skip controls scrolled partly out of view; a click there would land on something else.
            if hover.visibleRect.height < hover.bounds.height - 0.5 {
                continue
            }
            rects.append(panelRect(of: hover))
        }
        return rects
    }

    func panelRect(of view: NSView) -> CGRect {
        let rect = view.convert(view.bounds, to: nil)
        return CGRect(x: rect.minX, y: panel.frame.height - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The controls on one horizontal line, left to right.
    func line(at y: CGFloat, maxWidth: CGFloat = 200) -> [CGRect] {
        let matches = controls().filter { abs($0.midY - y) < 4 && $0.width < maxWidth }
        return matches.sorted { $0.minX < $1.minX }
    }

    func topLine() -> [CGPoint] {
        line(at: controls().map(\.midY).min()!).map(\.centre)
    }

    func bottomLine() -> [CGPoint] {
        line(at: controls().map(\.midY).max()!).map(\.centre)
    }

    func rowCentres() -> [CGPoint] {
        let rows = controls().filter { $0.width > 400 }
        return rows.sorted { $0.minY < $1.minY }.map(\.centre)
    }

    /// Editable text fields, top to bottom.
    func textFields() -> [(field: NSTextField, rect: CGRect)] {
        let fields = Self.allSubviews(of: host).compactMap { $0 as? NSTextField }.filter { $0.isEditable }
        return fields.map { ($0, panelRect(of: $0)) }.sorted { $0.1.minY < $1.1.minY }
    }

    func settleSorting() {
        for _ in 0..<40 where model.sortingTask != nil {
            pump(0.05)
        }
        assert(model.sortingTask == nil, "Sorting did not finish")
    }

    static func allSubviews(of view: NSView) -> [NSView] {
        var result = [view]
        for child in view.subviews {
            result += allSubviews(of: child)
        }
        return result
    }
}

extension CGRect {
    var centre: CGPoint { CGPoint(x: midX, y: midY) }
}

@MainActor @main struct UIInputTests {
    @MainActor static func main() throws {
        setvbuf(stdout, nil, _IONBF, 0)
        NSApplication.shared.setActivationPolicy(.accessory)
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let directory = output.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = UUID().uuidString
        let h = Harness(output: output, directory: directory, defaultsSuite: suite)
        let originalMouse = NSEvent.mouseLocation
        defer {
            h.tearDown()
            h.panel.orderOut(nil)
            h.defaults.removePersistentDomain(forName: suite)
            h.board.releaseGlobally()
            CGWarpMouseCursorPosition(CGPoint(x: originalMouse.x, y: h.screenTop - originalMouse.y))
        }
        h.pump(0.3)
        h.settleSorting()
        h.pump()
        try h.snapshot("start")

        let titleRow = h.topLine()
        assert(titleRow.count == 10, "Title row holds 5 filters, saved, palette, select, trash and settings: \(titleRow.count)")
        for index in 5..<9 {
            assert(titleRow[index + 1].x > titleRow[index].x)
        }
        // "./test-ui-inputs.sh palette", "settings", or "select" runs only those clicks.
        let only = CommandLine.arguments.dropFirst(2).first
        if only == "palette" {
            try paletteTests(h, titleRow: titleRow)
            h.model.shutdown()
            return
        }
        if only == "settings" {
            try settingsTests(h, gear: titleRow[9])
            h.model.shutdown()
            return
        }
        if only == "select" {
            try selectAndImagePreviewTests(h, selectIcon: titleRow[7])
            h.model.shutdown()
            return
        }
        try searchTests(h)
        try filterTests(h, titleRow: titleRow)
        try rowTests(h, titleRow: titleRow)
        try tabTests(h, titleRow: titleRow)
        try chipModalAndMoreTests(h)
        try editorTests(h, gear: titleRow[9])
        try settingsTests(h, gear: titleRow[9])
        try selectAndImagePreviewTests(h, selectIcon: titleRow[7])
        try paletteTests(h, titleRow: titleRow)
        try trashTests(h, titleRow: titleRow)
        h.model.shutdown()
    }

    static func searchField(_ h: Harness) -> CGRect {
        h.textFields().first!.rect
    }

    /// The clear button appears right of the field once there is text: 7 points of spacing, then a 14-point icon.
    static func clearSearch(_ h: Harness) {
        let field = searchField(h)
        h.click(field.maxX + 14, field.midY)
    }

    @MainActor static func searchTests(_ h: Harness) throws {
        let search = searchField(h)
        let searchX = search.minX + 20
        let searchY = search.midY
        let tabs = h.line(at: searchY)
        assert(tabs.count == 4, "All and three starter categories beside search (no More arrow by default): \(tabs.count)")
        assert(tabs[0].minX > search.maxX, "Tabs sit right of search")
        assert(search.width > 240, "Search widens to occupy More's space: \(search.width)")
        h.click(searchX, searchY)
        h.type("beta")
        assert(h.model.query == "beta", "query was \(h.model.query)")
        assert(h.model.entries.map(\.title) == ["beta 👋🏽"])
        try h.snapshot("search-beta")
        clearSearch(h)
        assert(h.model.query.isEmpty, "Clear button must empty the search")
        assert(h.model.entries.count == 3)
        h.click(searchX, searchY)
        h.type("👋🏽")
        assert(h.model.entries.map(\.title) == ["beta 👋🏽"], "emoji search: \(h.model.entries.map(\.title))")
        clearSearch(h)
        h.click(searchX, searchY)
        h.type("<tag> \"q\" 100%")
        assert(h.model.entries.count == 1)
        clearSearch(h)
        h.click(searchX, searchY)
        let long = String(repeating: "long text ", count: 200)
        h.type(long)
        assert(h.model.query == long, "long query length \(h.model.query.count)")
        assert(h.model.entries.isEmpty)
        assert(h.line(at: searchY).count == 4, "A long query never pushes the tabs away")
        try h.snapshot("search-long")
        let before = h.board.changeCount
        h.press(36)
        assert(h.board.changeCount == before && h.selections == 0, "Return with no results must do nothing")
        clearSearch(h)
        h.click(searchX, searchY)
        h.type("   ")
        assert(h.model.entries.isEmpty, "Spaces only should match nothing")
        clearSearch(h)
        h.click(searchX, searchY)
        h.type("ALPHA")
        h.press(36)
        assert(h.board.string(forType: .string) == "alpha" && h.selections == 1, "Return copies the first result")
        clearSearch(h)
        print("PASS: search beside the tabs: widens without More, typing, emoji, odd characters, 2000 characters, spaces, clear button and Return")
    }

    @MainActor static func filterTests(_ h: Harness, titleRow: [CGPoint]) throws {
        let spots = titleRow[0..<5].map { $0 }
        let savedIcon = titleRow[5]
        h.tap(savedIcon)
        assert(h.model.showsSavedOnly && h.model.filter == .all && h.model.entries.isEmpty, "Saved toggle starts empty")
        try h.snapshot("saved-empty")
        h.tap(savedIcon)
        assert(!h.model.showsSavedOnly && h.model.entries.count == 3, "Tapping Saved again turns it off")
        h.tap(spots[1])
        assert(h.model.filter == .text && h.model.entries.count == 3)
        h.tap(spots[2])
        assert(h.model.filter == .urls && h.model.entries.isEmpty)
        h.tap(spots[3])
        assert(h.model.filter == .numbers && h.model.entries.isEmpty)
        h.tap(spots[4])
        assert(h.model.filter == .images && h.model.entries.isEmpty)
        for _ in 0..<10 {
            h.tap(spots[1], settle: 0.01)
            h.tap(spots[0], settle: 0.01)
        }
        h.pump()
        assert(h.model.filter == .all, "20 fast taps end on All: \(h.model.filter)")
        h.tap(spots[1], count: 2)
        assert(h.model.filter == .text)
        h.tap(spots[0])
        print("PASS: All/Text/URLs/Numbers/Images filters, Saved toggle, 20 fast switches and double clicks")
    }

    @MainActor static func rowTests(_ h: Harness, titleRow: [CGPoint]) throws {
        let model = h.model
        let firstRowY = h.rowCentres()[0].y
        let rowButtons = h.controls().filter { $0.width == 22 && $0.height == 32 }
        assert(rowButtons.count == 9, "Eye, delete, and bookmark per row: \(rowButtons.count)")
        let maxButtonX = rowButtons.map(\.midX).max()!
        let minButtonX = rowButtons.map(\.midX).min()!
        let bookmarks = rowButtons.filter { abs($0.midX - maxButtonX) < 2 }.sorted { $0.minY < $1.minY }
        let eyes = rowButtons.filter { abs($0.midX - minButtonX) < 2 }.sorted { $0.minY < $1.minY }
        let deletes = rowButtons.filter { $0.midX > minButtonX + 4 && $0.midX < maxButtonX - 4 }.sorted { $0.minY < $1.minY }
        assert(bookmarks.count == 3 && deletes.count == 3 && eyes.count == 3, "Three eye, delete, and bookmark icons")
        assert(eyes[0].midX < deletes[0].midX && deletes[0].midX < bookmarks[0].midX, "Order: eye, delete, bookmark")
        let bookmarkX = bookmarks[0].midX
        let search = searchField(h)
        h.click(bookmarkX, firstRowY)
        assert(model.entries[0].isSaved, "Bookmark click saves")
        assert(!model.isConfirmingSavedRemoval, "Saving never asks")
        try h.snapshot("bookmarked")
        // Verify Saved toggle stacks with top-left tabs.
        h.tap(titleRow[5])
        assert(model.showsSavedOnly && model.entries.count == 1)
        h.tap(titleRow[4])
        assert(model.showsSavedOnly && model.filter == .images && model.entries.isEmpty, "Saved + Images is empty")
        h.tap(titleRow[0])
        assert(model.entries.count == 1, "Saved + All shows the saved clip")
        h.tap(titleRow[5])
        assert(!model.showsSavedOnly && model.entries.count == 3)

        h.click(bookmarkX, firstRowY)
        assert(model.isConfirmingSavedRemoval, "Removing asks first")
        try h.snapshot("confirm-remove")
        h.tap(titleRow[4])
        assert(model.filter == .all, "A click over a filter hits the backdrop, not the filter")
        assert(!model.isConfirmingSavedRemoval, "The backdrop click dismisses the confirmation")
        assert(model.entries[0].isSaved, "Dismissing keeps the item saved")
        h.click(search.minX + 20, search.midY)
        h.click(bookmarkX, firstRowY)
        assert(model.isConfirmingSavedRemoval)
        h.type("x")
        assert(model.query.isEmpty, "Typing does not reach search while the confirmation shows")
        model.cancelSavedRemoval()
        h.pump()
        h.click(bookmarkX, firstRowY, count: 2)
        assert(model.isConfirmingSavedRemoval, "A double click on a saved bookmark shows one confirmation")
        model.cancelSavedRemoval()
        h.pump()
        let order = model.entries.map(\.id)
        let second = model.entries[1]
        let rowPitch = h.rowCentres()[1].y - h.rowCentres()[0].y
        h.click(200, firstRowY + rowPitch)
        assert(h.board.string(forType: .string) == second.title, "Clicking a row copies it")
        assert(model.entries.map(\.id) == order, "With Reorder history off, the copied row keeps its place")
        let afterOne = h.selections
        h.click(200, firstRowY, count: 2)
        assert(h.selections == afterOne + 2, "Each click copies; a double click is harmless")
        assert(model.entries.count == 3)
        print("PASS: bookmark save, Saved toggle stacking, confirm on remove, blocked controls during confirm, row copy and double clicks")
    }

    @MainActor static func tabTests(_ h: Harness, titleRow: [CGPoint]) throws {
        let model = h.model
        let search = searchField(h)
        func tabs() -> [CGPoint] {
            h.line(at: searchField(h).midY).map(\.centre)
        }
        let spots = tabs()
        let widths = h.line(at: search.midY).map(\.width)
        assert(widths[1] > widths[0] && widths[3] > widths[1], "Each tab is as wide as its text: \(widths)")
        h.tap(spots[1])
        assert(model.categoryID == "work" && model.entries.map(\.title) == ["alpha"], "Work shows only work clips")
        try h.snapshot("tab-work")
        h.tap(spots[1])
        assert(model.categoryID == "work", "Tapping the chosen tab again keeps it")
        h.tap(spots[0])
        assert(model.categoryID == nil && model.entries.count == 3, "All shows everything")
        h.tap(spots[2])
        assert(model.categoryID == "personal" && model.entries.map(\.title) == ["beta 👋🏽"])
        h.tap(titleRow[4])
        assert(model.entries.isEmpty, "Images plus Personal is empty")
        try h.snapshot("tab-empty")
        h.tap(titleRow[0])
        h.click(search.minX + 20, search.midY)
        h.type("gamma")
        assert(model.entries.isEmpty, "Search stays inside the chosen category")
        clearSearch(h)
        for index in 0..<11 {
            h.tap(spots[1 + index % 3], settle: 0.01)
        }
        h.pump()
        assert(model.categoryID == "personal", "11 fast taps end on the last one tapped")
        h.tap(spots[3], count: 2)
        assert(model.categoryID == "creative", "A double click lands on it and stays")
        h.tap(spots[0])
        assert(model.categoryID == nil)
        print("PASS: All and each tab filter, a second tap keeps it, works with filters and search, fast taps and double clicks")
    }

    /// The open dropdown's rows, top to bottom.
    @MainActor static func menuRows(_ h: Harness) -> [CGRect] {
        h.controls().filter { $0.width > 150 && $0.width < 200 && $0.height >= 28 }.sorted { $0.minY < $1.minY }
    }

    /// Clicks a row's category chip to change its category, creates a 4th category so More appears, and tests More.
    @MainActor static func chipModalAndMoreTests(_ h: Harness) throws {
        let model = h.model
        let widthBeforeMore = searchField(h).width
        let firstRow = h.controls().filter { $0.width > 400 }.sorted { $0.minY < $1.minY }.first!
        let chipRect = h.controls().first { $0.minY > firstRow.minY && $0.maxY < firstRow.maxY && $0.minX < 120 && $0.height < 24 }!
        let selectionsBefore = h.selections
        h.tap(chipRect.centre)
        assert(model.isPickingCategoryForClip, "Clicking a clip's chip opens the category modal")
        assert(h.selections == selectionsBefore, "Clicking a chip does not copy the clip")
        try h.snapshot("chip-modal")

        // Backdrop click dismisses cleanly without changing or copying.
        h.click(30, 220)
        assert(!model.isPickingCategoryForClip && h.selections == selectionsBefore)

        // Pick an existing category from the modal.
        h.tap(chipRect.centre)
        let modalRows = h.controls().filter { $0.width > 240 && $0.width < 320 && $0.height == 28 }.sorted { $0.minY < $1.minY }
        assert(modalRows.count == 3, "Modal lists the 3 categories: \(modalRows.count)")
        h.tap(modalRows[0].centre)
        assert(!model.isPickingCategoryForClip && model.entries[0].categoryName == "Work", "Picking Work updates the chip")

        // Create a 4th category from the chip modal so More shows up and Search narrows.
        h.tap(chipRect.centre)
        let inputField = h.textFields().last!
        h.click(inputField.rect.midX, inputField.rect.midY)
        h.type("Travel")
        h.press(36)
        h.settleSorting()
        h.pump(0.2)
        assert(!model.isPickingCategoryForClip)
        assert(model.categoryList.categories.count == 4 && model.entries[0].categoryName == "Travel")
        let tabsWithMore = h.line(at: searchField(h).midY)
        assert(tabsWithMore.count == 5, "More appears once a 4th category is added: \(tabsWithMore.count)")
        assert(searchField(h).width < widthBeforeMore, "Search narrows to make room for More")

        // Test the More menu itself.
        let more = tabsWithMore.last!.centre
        h.tap(more)
        assert(model.openMenu == .more, "More opens its menu")
        try h.snapshot("more-menu")
        let rows = menuRows(h)
        assert(rows.count == 1, "More lists only overflow categories (Add/Edit moved to Settings): \(rows.count)")
        assert(rows[0].minY > more.y, "The menu opens under More")
        h.tap(rows[0].centre)
        assert(model.categoryID == model.categoryList.categories[3].id && model.openMenu == nil)
        assert(model.entries.count == 1 && model.entries[0].categoryName == "Travel")
        h.tap(more)
        h.click(60, 250)
        assert(model.openMenu == nil, "A click outside closes the menu")
        h.tap(more)
        h.tap(more)
        assert(model.openMenu == nil, "More again closes it")
        h.tap(more, count: 2)
        assert(model.openMenu == nil, "A double click opens and closes")
        model.selectCategory(nil)
        h.pump()
        print("PASS: chip modal changes or creates categories, reveals More dynamically, and More filters cleanly")
    }

    /// Editor parts found by their sizes.
    struct EditorParts {
        let handles: [CGRect]
        let removes: [CGRect]
        let names: [(field: NSTextField, rect: CGRect)]
        let add: CGRect?
        let done: CGRect
        let first: CGRect
        let last: CGRect
    }

    @MainActor static func editorParts(_ h: Harness) -> EditorParts {
        let all = h.controls()
        let handles = all.filter { $0.width == 22 && $0.height == 26 }.sorted { $0.minY < $1.minY }
        let removes = all.filter { $0.width == 24 && $0.height == 26 }.sorted { $0.minY < $1.minY }
        let add = all.first { $0.height == 26 && $0.width > 250 }
        let done = all.first { $0.width == 76 && $0.height == 28 }!
        let segments = all.filter { $0.height == 26 && $0.width > 30 && $0.width < 80 && $0.width != 76 }
        let lowest = segments.sorted { $0.minY > $1.minY }.prefix(2)
        let toggle = lowest.sorted { $0.minX < $1.minX }
        let names = Array(h.textFields().dropFirst())
        return EditorParts(handles: handles, removes: removes, names: names, add: add, done: done, first: toggle[0], last: toggle[1])
    }

    @MainActor static func openEditor(_ h: Harness, gear: CGPoint) {
        h.tap(gear)
        let rows = menuRows(h)
        // Row 3 is "Add/Edit categories" right below "Auto-paste".
        h.tap(rows[3].centre)
        h.pump(0.2)
    }

    /// Clicks the end of a name field, deletes everything and types a new name.
    @MainActor static func retype(_ h: Harness, _ rect: CGRect, _ text: String) {
        h.click(rect.maxX - 6, rect.midY)
        h.press(124)
        h.press(51, times: 24)
        if !text.isEmpty {
            h.type(text)
        }
    }

    @MainActor static func editorTests(_ h: Harness, gear: CGPoint) throws {
        let model = h.model
        openEditor(h, gear: gear)
        assert(model.categoryDraft != nil, "Settings > Add/Edit categories opens the sheet")
        assert(model.openMenu == nil)
        try h.snapshot("editor")
        var parts = editorParts(h)
        assert(parts.handles.count == 4 && parts.removes.count == 4 && parts.names.count == 4, "One row per category")
        assert(parts.names.map(\.field.stringValue) == ["Work", "Personal", "Creative", "Travel"])
        assert(parts.add != nil, "Add category shows below the rows")
        let bookmarkClicks = h.selections
        h.click(200, 400)
        assert(model.categoryDraft != nil, "A click on the backdrop keeps the sheet")
        assert(h.selections == bookmarkClicks, "and reaches nothing under it")

        retype(h, parts.names[0].rect, "Job")
        assert(model.categoryDraft!.name(id: "work") == "Job")
        retype(h, parts.names[0].rect, "")
        assert(model.categoryDraft!.problem == CategoryDraft.emptyNameProblem)
        h.pump(0.2)
        try h.snapshot("editor-empty-name")
        parts = editorParts(h)
        h.tap(parts.done.centre)
        assert(model.categoryDraft != nil, "Done waits while a name is empty")
        retype(h, parts.names[0].rect, "personal")
        assert(model.categoryDraft!.problem == CategoryDraft.sameNameProblem)
        h.tap(parts.done.centre, count: 2)
        assert(model.categoryDraft != nil)
        retype(h, parts.names[0].rect, String(repeating: "x", count: 30))
        assert(model.categoryDraft!.name(id: "work").count == ClipCategory.maxNameLength)
        retype(h, parts.names[0].rect, "Job 👋🏽 <b>&")
        assert(model.categoryDraft!.name(id: "work") == "Job 👋🏽 <b>&" && model.categoryDraft!.problem == nil)
        print("PASS: renaming by typing; empty, same and too-long names hold Done; odd characters work")

        h.tap(parts.add!.centre)
        parts = editorParts(h)
        assert(parts.names.count == 5, "Add category adds a row")
        assert(parts.names[4].field.currentEditor() != nil, "The new row has the cursor")
        h.type("Recipes")
        assert(model.categoryDraft!.rows.last!.name == "Recipes")
        for _ in 0..<5 {
            h.tap(editorParts(h).add!.centre, settle: 0.05)
            h.type("n")
        }
        h.pump(0.2)
        try h.snapshot("editor-full")
        parts = editorParts(h)
        assert(model.categoryDraft!.rows.count == ClipCategory.maxCount && parts.add == nil)
        assert(parts.names.last!.field.stringValue == "n")
        assert(model.categoryDraft!.problem == CategoryDraft.sameNameProblem)
        for _ in 0..<5 {
            h.tap(editorParts(h).removes.last!.centre, settle: 1.1)
        }
        parts = editorParts(h)
        assert(model.categoryDraft!.rows.count == 5 && parts.add != nil)
        h.tap(parts.removes[4].centre, count: 2, settle: 0.5)
        assert(model.categoryDraft!.rows.count == 4, "A double click on × removes only one row")
        for _ in 0..<3 {
            h.tap(editorParts(h).removes.last!.centre, settle: 0.5)
        }
        assert(model.categoryDraft!.rows.count == 1)
        h.tap(editorParts(h).removes[0].centre, settle: 0.5)
        assert(model.categoryDraft!.rows.count == 1, "The last category can't be removed")
        print("PASS: add focuses and scrolls to the new row, stops at 10, remove stops at 1, double click removes one")

        model.cancelCategoryDraft()
        h.pump()
        openEditor(h, gear: gear)
        parts = editorParts(h)
        let travelID = model.categoryList.categories[3].id
        let pitch = parts.handles[1].midY - parts.handles[0].midY
        h.drag(from: parts.handles[0].centre, to: CGPoint(x: parts.handles[0].midX, y: parts.handles[0].midY + pitch * 2))
        assert(model.categoryDraft!.rows.map(\.id) == ["personal", "creative", "work", travelID])
        parts = editorParts(h)
        h.drag(from: parts.handles[3].centre, to: CGPoint(x: parts.handles[3].midX, y: parts.handles[3].midY - pitch * 9))
        assert(model.categoryDraft!.rows.first!.id == travelID)
        h.tap(parts.last.centre)
        assert(model.categoryDraft!.allIsLast)
        h.tap(parts.first.centre)
        h.tap(parts.last.centre, count: 2)
        assert(model.categoryDraft!.allIsLast)
        try h.snapshot("editor-moved")
        h.tap(parts.done.centre)
        assert(model.categoryDraft == nil)
        h.pump(0.2)
        let tabs = h.line(at: searchField(h).midY)
        assert(tabs.count == 5)
        h.tap(tabs[3].centre)
        assert(model.categoryID == nil)
        h.tap(tabs[0].centre)
        assert(model.categoryID == travelID)
        try h.snapshot("tabs-all-last")
        h.tap(tabs[3].centre)
        print("PASS: dragging dots reorders, First/Last moves All, Done saves and tabs follow")
    }

    @MainActor static func settingsTests(_ h: Harness, gear: CGPoint) throws {
        let model = h.model
        h.tap(gear)
        assert(model.openMenu == .settings, "The gear opens settings")
        try h.snapshot("settings-menu")
        let rows = menuRows(h)
        assert(rows.count == 5, "Reorder history, Save images as files, Auto-paste, Add/Edit categories, and Quit: \(rows.count)")
        assert(!model.reordersHistory)
        assert(!model.autoPaste)
        h.tap(rows[0].centre)
        assert(model.reordersHistory && h.defaults.bool(forKey: ClipboardModel.reorderKey))
        assert(model.openMenu == .settings)
        try h.snapshot("settings-reorder-on")
        h.tap(rows[0].centre, count: 2)
        assert(model.reordersHistory)
        let order = model.entries.map(\.id)
        h.tap(gear)
        let rowPitch = h.rowCentres()[1].y - h.rowCentres()[0].y
        h.click(200, h.rowCentres()[0].y + rowPitch)
        assert(model.entries[0].id == order[1], "With reordering on, a copied row moves to the top")
        h.tap(gear)
        h.tap(menuRows(h)[0].centre)
        assert(!model.reordersHistory)
        assert(!model.savesImagesAsFiles)
        h.tap(menuRows(h)[1].centre)
        assert(model.savesImagesAsFiles && h.defaults.bool(forKey: ClipboardModel.imageFilesKey))
        assert(model.store?.savesImagesAsFiles == true)
        assert(!model.reordersHistory)
        assert(model.openMenu == .settings)
        try h.snapshot("settings-image-files-on")
        h.tap(menuRows(h)[1].centre, count: 2)
        assert(model.savesImagesAsFiles)
        for _ in 0..<7 {
            h.tap(menuRows(h)[1].centre, settle: 0.03)
        }
        h.pump()
        assert(!model.savesImagesAsFiles && !h.defaults.bool(forKey: ClipboardModel.imageFilesKey))
        h.tap(menuRows(h)[2].centre)
        assert(model.autoPaste && h.defaults.bool(forKey: ClipboardModel.autoPasteKey))
        h.tap(menuRows(h)[2].centre)
        assert(!model.autoPaste && !h.defaults.bool(forKey: ClipboardModel.autoPasteKey))
        h.tap(menuRows(h)[4].centre)
        assert(h.quits == 1, "Quit Clipboard quits")
        h.tap(gear)
        h.pump()
        if model.openMenu != nil {
            h.tap(gear)
        }
        assert(model.openMenu == nil)
        print("PASS: settings has Reorder history, Save images as files, Auto-paste, Add/Edit categories, and Quit")
    }

    @MainActor static func selectAndImagePreviewTests(_ h: Harness, selectIcon: CGPoint) throws {
        let model = h.model
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<320 {
            for y in 0..<200 {
                bitmap.setColor(NSColor(deviceRed: CGFloat(x) / 320, green: 0.35, blue: CGFloat(y) / 200, alpha: 1), atX: x, y: y)
            }
        }
        h.board.clearContents()
        h.board.setData(bitmap.representation(using: .png, properties: [:])!, forType: .png)
        model.poll()
        h.settleSorting()
        h.pump()

        // Test image hover preview and click smooth expansion!
        let thumbRect = h.controls().first { abs($0.width - 42) < 1 && abs($0.height - 42) < 1 }!
        let thumbScreen = h.screenPoint(thumbRect.midX, thumbRect.midY)
        CGWarpMouseCursorPosition(thumbScreen)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: thumbScreen, mouseButton: .left)?.post(tap: .cghidEventTap)
        h.pump(0.15)
        assert(model.hoveredImage?.clipID == model.entries[0].id, "Hovering thumbnail opens hover preview")
        try h.snapshot("image-hover")

        let beforeExpandCopies = h.selections
        h.tap(thumbRect.centre, settle: 0.4)
        assert(model.hoveredImage == nil, "Hover preview disappears immediately on click")
        assert(model.expandedImage?.clipID == model.entries[0].id && model.isImageExpanded, "Thumbnail expands smoothly inside the panel")
        assert(h.selections == beforeExpandCopies, "Clicking thumbnail expands instead of copying")
        try h.snapshot("image-expanded")

        h.click(280, 220, settle: 0.4)
        assert(model.expandedImage == nil, "Clicking expanded image closes it smoothly")
        print("PASS: thumbnail hover previews beside cursor, click removes hover instantly and expands smoothly")

        let titles = model.entries.map(\.title)
        let order = model.entries.map(\.id)
        h.tap(selectIcon)
        assert(model.isSelecting, "The select icon starts Select mode")
        h.pump(0.2)
        assert(h.controls().filter { $0.width == 28 && $0.height == 32 }.isEmpty, "Boxes replace the bookmarks")
        let rows = h.rowCentres()
        assert(rows.count == 4)
        let footer = h.bottomLine()
        assert(footer.count == 2 && footer[0].y > rows.last!.y, "Cancel and Done sit at the foot")
        let done = footer[1]
        let cancel = footer[0]
        let before = h.selections
        let clipboard = h.board.changeCount
        h.tap(done)
        assert(model.isSelecting && h.selections == before && h.board.changeCount == clipboard)
        h.tap(rows[3])
        h.tap(rows[1])
        assert(model.selection!.ids == [order[3], order[1]], "Taps pick in order")
        assert(h.selections == before)
        h.tap(rows[0])
        assert(model.selectionNote == ClipSelection.imagesBlocked)
        try h.snapshot("select-two")
        h.tap(rows[2], count: 2)
        assert(model.selection!.ids == [order[3], order[1]])
        h.tap(rows[1])
        h.tap(rows[1])
        assert(model.selection!.ids == [order[3], order[1]])
        h.tap(done)
        assert(!model.isSelecting && h.selections == before + 1)
        assert(h.board.string(forType: .string) == "\(titles[3])\n\(titles[1])", "Multi-select text joins with newlines")
        assert(model.entries.map(\.id) == order)
        h.tap(selectIcon)
        h.tap(rows[0])
        assert(model.selection!.group == .image)
        h.tap(rows[1])
        assert(model.selectionNote == ClipSelection.textBlocked)
        h.tap(cancel)
        assert(!model.isSelecting && model.selectionNote == nil)
        h.tap(selectIcon, count: 2)
        assert(!model.isSelecting)
        h.tap(selectIcon)
        for _ in 0..<9 {
            h.tap(rows[2], settle: 0.01)
        }
        h.pump()
        assert(model.selection!.ids == [order[2]])
        h.tap(selectIcon)
        assert(!model.isSelecting)
        print("PASS: Select mode picks in order, refuses mixing, Done joins with newlines, Cancel and fast taps")

        // Shift-clicking anywhere in an entry (body, thumbnail, chip, eye, delete, bookmark) starts Select mode.
        let beforeShift = h.selections
        let normalRows = h.controls().filter { $0.width > 400 }.sorted { $0.minY < $1.minY }
        assert(normalRows.count == 4)
        // 1. Shift-click body of text row 3, Shift-click row 1, then press Return to finish.
        h.tap(normalRows[3].centre, flags: .maskShift)
        assert(model.isSelecting && model.selection?.ids == [order[3]] && h.selections == beforeShift, "Shift-click on row body enters Select mode")
        h.tap(normalRows[1].centre, flags: .maskShift)
        assert(model.selection?.ids == [order[3], order[1]])
        h.press(36)
        assert(!model.isSelecting && h.selections == beforeShift + 1, "Return finishes Shift-click selection")
        assert(h.board.string(forType: .string) == "\(titles[3])\n\(titles[1])")

        // 2. Shift-click on an image thumbnail selects the image instead of expanding it, and Done finishes it.
        let imgThumb = h.controls().first { abs($0.width - 42) < 1 && abs($0.height - 42) < 1 }!
        h.tap(imgThumb.centre, flags: .maskShift)
        assert(model.isSelecting && model.expandedImage == nil && model.hoveredImage == nil, "Shift-click on thumbnail selects instead of expanding")
        assert(model.selection?.ids == [order[0]])
        let doneButton = h.bottomLine()[1]
        h.tap(doneButton)
        assert(!model.isSelecting && h.selections == beforeShift + 2, "Done finishes Shift-click image selection")

        // 3. Shift-click on a category chip selects the entry instead of opening the category picker.
        let textRowRect = h.controls().filter { $0.width > 400 }.sorted { $0.minY < $1.minY }[1]
        let chipRect = h.controls().first { $0.minY > textRowRect.minY && $0.maxY < textRowRect.maxY && $0.minX < 120 && $0.height < 24 }!
        h.tap(chipRect.centre, flags: .maskShift)
        assert(model.isSelecting && !model.isPickingCategoryForClip && model.selection?.ids == [order[1]], "Shift-click on category chip selects row")
        model.cancelSelection()
        h.pump()

        // 4. Shift-click on Eye, Delete, and Bookmark icons selects the entry instead of hiding, deleting, or saving.
        let rowActionButtons = h.controls().filter { $0.width == 22 && $0.height == 32 && $0.minY > textRowRect.minY && $0.maxY < textRowRect.maxY }.sorted { $0.minX < $1.minX }
        assert(rowActionButtons.count == 3, "Expected eye, delete, and bookmark on row: \(rowActionButtons.count)")
        let countBefore = model.entries.count
        let savedBefore = model.entries[1].isSaved

        // Eye icon
        h.tap(rowActionButtons[0].centre, flags: .maskShift)
        assert(model.isSelecting && !model.isLabelingHiddenClip && model.selection?.ids == [order[1]], "Shift-click on eye button selects row")
        model.cancelSelection()
        h.pump()

        // Delete icon
        h.tap(rowActionButtons[1].centre, flags: .maskShift)
        assert(model.isSelecting && model.entries.count == countBefore && model.selection?.ids == [order[1]], "Shift-click on delete button selects row")
        model.cancelSelection()
        h.pump()

        // Bookmark icon -> also add a second clip and finish with numpad Enter (76).
        h.tap(rowActionButtons[2].centre, flags: .maskShift)
        assert(model.isSelecting && model.entries[1].isSaved == savedBefore && model.selection?.ids == [order[1]], "Shift-click on bookmark button selects row")
        h.tap(h.rowCentres()[2], flags: .maskShift)
        assert(model.selection?.ids == [order[1], order[2]])
        h.press(76, flags: .maskNumericPad)
        assert(!model.isSelecting && h.selections == beforeShift + 3, "Numpad Enter finishes Shift-click selection")
        assert(h.board.string(forType: .string) == "\(titles[1])\n\(titles[2])")

        // 5. Shift-clicking after focusing SearchField still finishes cleanly on Return.
        let search = searchField(h)
        h.click(search.minX + 20, search.midY)
        assert(model.isSearchFocused)
        h.tap(h.rowCentres()[2], flags: .maskShift)
        h.tap(h.rowCentres()[3], flags: .maskShift)
        h.press(36)
        assert(!model.isSelecting && h.selections == beforeShift + 4, "Return finishes Shift-click selection even when Search was focused")
        assert(h.board.string(forType: .string) == "\(titles[2])\n\(titles[3])")

        // 6. Shift-clicking after focusing AccentPicker HexField clears HexField focus so Return finishes Select mode.
        model.isPickingAccent = true
        h.pump(0.2)
        let hexField = h.textFields().first { abs($0.rect.width - HexField.width) < 30 }!.rect
        h.click(hexField.midX, hexField.midY)
        assert(h.panel.firstResponder is NSTextView && !model.isSearchFocused, "HexField should hold text focus")
        let searchBelowPicker = h.textFields().first { $0.rect.width > 120 }!.rect
        let visibleClipRows = h.controls().filter { $0.width > 400 && $0.minY > searchBelowPicker.maxY }.sorted { $0.minY < $1.minY }.map(\.centre)
        assert(visibleClipRows.count >= 2, "Need image plus text row visible below AccentPicker: \(visibleClipRows.count)")
        h.tap(visibleClipRows[1], flags: .maskShift)
        assert(model.isSelecting && model.selection?.ids == [order[1]])
        assert(!(h.panel.firstResponder is NSTextView), "Shift-clicking a row clears non-search text focus")
        h.press(36)
        assert(!model.isSelecting && h.selections == beforeShift + 5, "Return finishes Shift-click selection even after HexField was focused")
        assert(h.board.string(forType: .string) == titles[1])
        model.isPickingAccent = false
        h.pump()

        // 7. Shift-clicking twice unpicks to 0; Return does nothing while empty; Escape exits Select mode.
        h.tap(h.rowCentres()[1], flags: .maskShift)
        h.tap(h.rowCentres()[1], flags: .maskShift)
        assert(model.isSelecting && model.selection?.ids.isEmpty == true)
        h.press(36)
        assert(model.isSelecting && h.selections == beforeShift + 5)
        h.press(53)
        assert(!model.isSelecting)
        print("PASS: Shift-clicking anywhere in an entry selects it and finishes via Done, Return, or Enter")
    }

    @MainActor static func paletteTests(_ h: Harness, titleRow: [CGPoint]) throws {
        let model = h.model
        let palette = titleRow[6]
        h.tap(palette)
        assert(model.isPickingAccent, "The palette icon opens the picker")
        h.pump(0.2)
        try h.snapshot("accent-picker")
        let swatches = h.controls().filter { $0.width == 20 && $0.height == 20 }.sorted { $0.minX < $1.minX }
        assert(swatches.count == AccentColor.presets.count, "One swatch per preset: \(swatches.count)")
        let resetRect = h.line(at: swatches[0].midY).last!
        let reset = resetRect.centre
        let hexBox = h.textFields().first { abs($0.rect.midY - swatches[0].midY) < 6 }!
        let hex = hexBox.rect.centre
        assert(hexBox.rect.maxX < resetRect.minX)
        let wide = h.controls().filter { $0.width > 300 && $0.minY > swatches[0].maxY }.sorted { $0.minY < $1.minY }
        let square = wide[0]
        let bar = wide[1]
        assert(square.height == ShadeSquare.height)
        assert(bar.height == 20 && bar.minY > square.maxY)
        assert(abs(square.minX - swatches[0].minX) < 1 && abs(square.maxX - resetRect.maxX) < 1)

        for (index, preset) in AccentColor.presets.enumerated() {
            h.tap(swatches[index].centre)
            assert(model.accent == preset.color, "\(preset.name) swatch picks \(preset.name)")
        }
        assert(model.accent.hex == "#FFFFFF", "The last swatch is white")
        assert(h.defaults.string(forKey: ClipboardModel.accentKey) == "#FFFFFF")
        h.tap(swatches.last!.centre, count: 2)
        assert(model.accent.hex == "#FFFFFF")

        func hue(of accent: AccentColor) -> Double {
            AccentShade(accent).hue
        }
        h.click((bar.minX + bar.maxX) / 2, bar.midY)
        assert(abs(hue(of: model.accent) - 0.5) < 0.03)
        assert(abs(AccentShade(model.accent).saturation - AccentShade.softSaturation) < 0.03)
        h.click(bar.minX + 1, bar.midY)
        let start = hue(of: model.accent)
        assert(start < 0.03 || start > 0.97)
        h.drag(from: CGPoint(x: bar.minX + 2, y: bar.midY), to: CGPoint(x: bar.maxX + 60, y: bar.midY), steps: 10)
        let end = hue(of: model.accent)
        assert(end > 0.97 || end < 0.03)

        h.tap(CGPoint(x: (bar.minX + bar.maxX) / 2, y: bar.midY))
        h.drag(from: CGPoint(x: square.midX, y: square.midY), to: CGPoint(x: square.minX - 40, y: square.minY - 40), steps: 8)
        assert(model.accent.hex == "#FFFFFF")
        h.drag(from: CGPoint(x: square.midX, y: square.midY), to: CGPoint(x: square.maxX + 40, y: square.maxY + 40), steps: 8)
        assert(model.accent.hex == "#000000")
        h.click(square.maxX - 1, square.minY + 1)
        let vivid = AccentShade(model.accent)
        assert(vivid.saturation > 0.97 && vivid.brightness > 0.97 && abs(vivid.hue - 0.5) < 0.03)
        h.click(square.midX, square.midY, count: 2)
        let middle = AccentShade(model.accent)
        assert(abs(middle.saturation - 0.5) < 0.05 && abs(middle.brightness - 0.5) < 0.05)
        h.click(square.minX + 1, square.midY)
        let greyShade = AccentShade(model.accent)
        assert(greyShade.saturation < 0.03 && abs(greyShade.brightness - 0.5) < 0.05)

        func typeHex(_ text: String, submit: Bool) {
            h.tap(hex)
            let editor = h.panel.firstResponder as? NSTextView
            assert(editor != nil)
            editor?.selectAll(nil)
            h.type(text)
            if submit {
                h.press(36)
            }
        }
        typeHex("ffffff", submit: false)
        assert(model.accent.hex == "#FFFFFF")
        typeHex("12", submit: true)
        assert(model.accent.hex == "#FFFFFF")
        typeHex("#0f0", submit: true)
        assert(model.accent.hex == "#00FF00")
        typeHex("  zz#ab cd ef9", submit: false)
        assert(model.accent.hex == "#ABCDEF")
        typeHex("1234567890", submit: true)
        assert(model.accent.hex == "#123456")
        typeHex("💥🎨", submit: true)
        assert(model.accent.hex == "#123456")
        typeHex("", submit: false)
        h.press(51, times: 8)
        h.press(36)
        assert(model.accent.hex == "#123456")
        typeHex("000000", submit: true)
        assert(model.accent.hex == "#000000")
        h.tap(hex, count: 2)
        typeHex("FFF", submit: true)
        assert(model.accent.hex == "#FFFFFF")
        h.tap(swatches[0].centre)
        typeHex("ABC", submit: false)
        h.tap(swatches[4].centre)
        assert(model.accent == AccentColor.presets[4].color)
        typeHex("fff", submit: false)
        h.tap(swatches[4].centre)
        h.pump(0.2)
        assert(model.accent == AccentColor.presets[4].color)

        h.click(10, 200)
        if let rest = try h.screenImage() {
            assert(Self.isGrey(rest, around: titleRow[7], in: h), "A closed icon is plain grey, not multicolour")
        }
        h.tap(swatches.last!.centre)
        h.pump(0.2)
        if let whiteRep = try h.screenImage() {
            let whiteScale = CGFloat(whiteRep.pixelsWide) / h.host.bounds.width
            func isWhite(_ point: CGPoint) -> Bool {
                for dx in stride(from: CGFloat(-6), through: 6, by: 1) {
                    for dy in stride(from: CGFloat(-6), through: 6, by: 1) {
                        let pixel = whiteRep.colorAt(x: Int((point.x + dx) * whiteScale), y: Int((point.y + dy) * whiteScale))!.usingColorSpace(.sRGB)!
                        if pixel.brightnessComponent > 0.6 && pixel.saturationComponent < 0.08 {
                            return true
                        }
                    }
                }
                return false
            }
            let whiteSegment = h.controls().first { abs($0.midX - titleRow[0].x) < 2 && abs($0.midY - titleRow[0].y) < 2 }!
            assert(isWhite(CGPoint(x: whiteSegment.minX + 3, y: whiteSegment.midY)))
        }
        try h.snapshot("accent-white")

        h.tap(swatches[4].centre)
        h.pump(0.2)
        let lime = AccentColor.presets[4].color
        if let rep = try h.screenImage() {
            let scale = CGFloat(rep.pixelsWide) / h.host.bounds.width
            func tinted(_ point: CGPoint) -> Bool {
                for dx in stride(from: CGFloat(-6), through: 6, by: 1) {
                    for dy in stride(from: CGFloat(-6), through: 6, by: 1) {
                        let pixel = rep.colorAt(x: Int((point.x + dx) * scale), y: Int((point.y + dy) * scale))!.usingColorSpace(.sRGB)!
                        if abs(Double(pixel.hueComponent) - hue(of: lime)) < 0.04 && pixel.saturationComponent > 0.3 {
                            return true
                        }
                    }
                }
                return false
            }
            let segment = h.controls().first { abs($0.midX - titleRow[0].x) < 2 && abs($0.midY - titleRow[0].y) < 2 }!
            assert(tinted(CGPoint(x: segment.minX + 3, y: segment.midY)))
            assert(!tinted(h.topLine()[8]), "The closed trash icon stays grey")
            assert(tinted(palette), "The open palette icon is accent coloured")
        }
        try h.snapshot("accent-lime")
        h.tap(reset)
        assert(model.accent == .defaultColor && h.defaults.string(forKey: ClipboardModel.accentKey) == AccentColor.defaultColor.hex, "Reset returns to D4CFCF")
        h.tap(reset, count: 2)
        assert(model.accent == .defaultColor)
        h.tap(palette)
        assert(!model.isPickingAccent)
        if let closed = try h.screenImage() {
            assert(Self.isGrey(closed, around: palette, in: h))
        }
        h.tap(palette, count: 2)
        assert(!model.isPickingAccent)
        print("PASS: palette: every swatch incl. Stone and White, shade square, hue bar, hex edge cases, tint, reset to D4CFCF")
    }

    /// True when no strongly coloured pixel sits near the point.
    @MainActor static func isGrey(_ rep: NSBitmapImageRep, around point: CGPoint, in h: Harness) -> Bool {
        let scale = CGFloat(rep.pixelsWide) / h.host.bounds.width
        for dx in stride(from: CGFloat(-7), through: 7, by: 1) {
            for dy in stride(from: CGFloat(-7), through: 7, by: 1) {
                let pixel = rep.colorAt(x: Int((point.x + dx) * scale), y: Int((point.y + dy) * scale))!.usingColorSpace(.sRGB)!
                if pixel.saturationComponent > 0.25 && pixel.brightnessComponent > 0.2 {
                    return false
                }
            }
        }
        return true
    }

    @MainActor static func trashTests(_ h: Harness, titleRow: [CGPoint]) throws {
        let model = h.model
        let trash = titleRow[8]
        func clickSheetButton(_ title: String) {
            let sheet = h.panel.attachedSheet!
            let button = Harness.allSubviews(of: sheet.contentView!).compactMap { $0 as? NSButton }.first { $0.title == title }!
            let rect = sheet.convertToScreen(button.convert(button.bounds, to: nil))
            let point = CGPoint(x: rect.midX, y: h.screenTop - rect.midY)
            CGWarpMouseCursorPosition(point)
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            }
            h.pump(0.4)
        }
        let count = model.entries.count
        let clipboardBefore = h.board.string(forType: .string)
        h.tap(trash)
        h.pump(0.3)
        assert(h.panel.attachedSheet != nil)
        h.press(53)
        h.pump(0.4)
        assert(h.panel.attachedSheet == nil && model.entries.count == count)
        h.tap(trash, count: 2)
        h.pump(0.3)
        assert(h.panel.attachedSheet != nil)
        h.press(36)
        h.pump(0.4)
        assert(h.panel.attachedSheet != nil && model.entries.count == count)
        h.press(53)
        h.pump(0.4)
        assert(h.panel.attachedSheet == nil)
        h.tap(trash)
        h.pump(0.3)
        clickSheetButton("Cancel")
        assert(model.entries.count == count)
        h.tap(trash)
        h.pump(0.3)
        clickSheetButton("Clear History")
        assert(model.entries.isEmpty)
        assert(h.board.string(forType: .string) == clipboardBefore)
        assert(h.store.savedEntries.count == 1)
        try h.snapshot("cleared")
        h.tap(titleRow[5])
        assert(model.showsSavedOnly && model.entries.count == 1)
        print("PASS: trash asks first; Escape, Return, double click and Cancel keep history; Clear History keeps saved items")
    }
}

