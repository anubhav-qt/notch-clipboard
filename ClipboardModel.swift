import AppKit
import ImageIO

/// One row in the panel, made ready for display.
struct Clip: Identifiable {
    let id: String
    let title: String
    let kind: String
    let created: Double
    let isSaved: Bool
    let isHidden: Bool
    /// The category chip, or nil when the clip has none (yet).
    let categoryName: String?

    static let imageTitle = "Copied image / screenshot"

    /// Short, single-line-friendly title. Blank text gets a visible name.
    static func displayTitle(for label: String) -> String {
        let short = String(label.prefix(800))
        if short.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Blank text"
        }
        var title = short.replacingOccurrences(of: "\r\n", with: "  ")
        title = title.replacingOccurrences(of: "\r", with: "  ")
        title = title.replacingOccurrences(of: "\n", with: "  ")
        return title
    }

    /// Hidden entries show only their user label; images otherwise show the model's title when there is one.
    static func title(for entry: ClipboardEntry) -> String {
        if let hiddenLabel = entry.hiddenLabel {
            return hiddenLabel
        }
        if entry.kind == "Image" {
            return entry.title ?? imageTitle
        }
        return displayTitle(for: entry.label)
    }
}

/// Loads the bundled placeholder cat thumbnail once for hidden image clips.
@MainActor enum HiddenImageAsset {
    static let thumbnail: NSImage? = loadThumbnail()

    private static func loadThumbnail() -> NSImage? {
        let candidates: [URL?] = [
            Bundle.main.url(forResource: "hidden-cat", withExtension: "jpg"),
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("resources/hidden-cat.jpg")
        ]
        for candidate in candidates {
            guard let url = candidate, let data = try? Data(contentsOf: url) else { continue }
            if let image = ClipboardModel.makeThumbnail(from: data, maxPixelSize: 200) {
                return image
            }
        }
        return nil
    }
}

/// The small dropdowns that open inside the panel.
enum PanelMenu {
    case more
    case settings
}

/// Hovering a row thumbnail floats a bigger copy next to the cursor inside the panel.
struct HoveredImagePreview: Equatable {
    let clipID: String
    let cursor: CGPoint
}

/// Separate observable state so moving the pointer over a thumbnail redraws only the floating preview card.
@MainActor final class HoverPreviewState: ObservableObject {
    @Published var current: HoveredImagePreview?
}

/// Clicking a row thumbnail smoothly grows it from its exact small frame inside the panel.
struct ExpandedImagePreview: Equatable {
    let clipID: String
    let sourceRect: CGRect
}

@MainActor final class ClipboardModel: ObservableObject {
    @Published var entries: [Clip] = []
    @Published var query = "" { didSet { reload() } }
    @Published var filter: ClipboardFilter = .all { didSet { reload() } }
    @Published var showsSavedOnly = false { didSet { reload() } }
    /// The chosen category tab; nil is All.
    @Published var categoryID: String? { didSet { reload() } }
    @Published private(set) var categoryList: CategoryList
    @Published private(set) var categoriesAvailable = false
    /// The Add/Edit sheet's working copy; nil while the sheet is closed.
    @Published var categoryDraft: CategoryDraft?
    /// The clip whose category chip was clicked; nil while the chip modal is closed.
    @Published private(set) var categoryPickerClipID: String?
    /// The clip waiting for a custom hidden label; nil while the hide modal is closed.
    @Published private(set) var hideLabelClipID: String?
    let hoverPreview = HoverPreviewState()
    var hoveredImage: HoveredImagePreview? {
        get { hoverPreview.current }
        set {
            if hoverPreview.current != newValue {
                hoverPreview.current = newValue
            }
        }
    }
    @Published private(set) var expandedImage: ExpandedImagePreview?
    @Published var isImageExpanded = false
    /// Optional 0...1 progress override used by offscreen preview recording.
    @Published var imageExpandProgressOverride: CGFloat?
    @Published var openMenu: PanelMenu?
    @Published var reordersHistory: Bool {
        didSet {
            defaults.set(reordersHistory, forKey: Self.reorderKey)
            store?.reordersHistory = reordersHistory
        }
    }
    @Published var savesImagesAsFiles: Bool {
        didSet {
            defaults.set(savesImagesAsFiles, forKey: Self.imageFilesKey)
            store?.savesImagesAsFiles = savesImagesAsFiles
        }
    }
    @Published var autoPaste: Bool {
        didSet {
            defaults.set(autoPaste, forKey: Self.autoPasteKey)
        }
    }
    /// The keyboard-focused clip row, or nil when keyboard navigation has not started.
    @Published var focusedClipID: String?
    private var keyboardFocusActive = false
    @Published var isSearchFocused = false
    @Published var focusSearchTrigger = 0
    @Published var blurSearchTrigger = 0
    /// Select mode's picks; nil while Select mode is off.
    @Published private(set) var selection: ClipSelection?
    @Published private(set) var selectionNote: String?
    @Published var accent: AccentColor { didSet { defaults.set(accent.hex, forKey: Self.accentKey) } }
    @Published var isPickingAccent = false
    @Published var notice: String?
    @Published var notchHeight: CGFloat = 0
    @Published var notchWidth: CGFloat = 165
    @Published private(set) var pendingSavedRemovalID: String?
    @Published var skipPendingRemovalConfirmation = false
    private var pendingSavedRemovalDeletesEntry = false
    private(set) var skipsSavedRemovalConfirmation = false
    private(set) var store: ClipboardStore?
    let imageBatchPaster: ImageBatchPaster
    let categorizer: ClipCategorizer?
    let textRecognizer: ImageTextRecognizer?
    private let defaults: UserDefaults
    /// The sorting job in flight, if any.
    var sortingTask: Task<Void, Never>?
    /// The Vision OCR job in flight, if any.
    var ocrTask: Task<Void, Never>?
    /// Bumped when the category list changes, so answers about the old list are dropped.
    var sortingVersion = 0
    private var noteTask: Task<Void, Never>?
    private var collapseTask: Task<Void, Never>?
    /// Seconds to wait before asking a busy model again.
    var retryDelay: TimeInterval = 30
    /// Seconds the Select mode note stays up.
    var noteDuration: TimeInterval = 2.5
    static let accentKey = "accentColor"
    static let reorderKey = "reorderHistory"
    static let imageFilesKey = "saveImagesAsFiles"
    static let autoPasteKey = "autoPaste"
    private let imageCache = NSCache<NSString, NSImage>()
    private let previewCache = NSCache<NSString, NSImage>()
    var selected: (() -> Void)?
    var removalRequested: (() -> Void)?
    var slowWork: ((String, TimeInterval) -> Void)?

    var isConfirmingSavedRemoval: Bool { pendingSavedRemovalID != nil }
    var isPickingCategoryForClip: Bool { categoryPickerClipID != nil }
    var isLabelingHiddenClip: Bool { hideLabelClipID != nil }
    var isSelecting: Bool { selection != nil }

    /// Something is waiting on the user, so the panel must not close by itself.
    var holdsPanelOpen: Bool {
        isConfirmingSavedRemoval || categoryDraft != nil || isPickingCategoryForClip || isLabelingHiddenClip || isSelecting
    }

    init(
        store: ClipboardStore? = nil,
        categorizer: ClipCategorizer? = makeAppleCategorizer(),
        defaults: UserDefaults = .standard,
        imageBatchPaster: ImageBatchPaster? = nil,
        textRecognizer: ImageTextRecognizer? = VisionTextRecognizer()
    ) {
        imageCache.totalCostLimit = 24 * 1024 * 1024
        previewCache.totalCostLimit = 24 * 1024 * 1024
        let resolvedStore = store ?? ClipboardStore()
        self.store = resolvedStore
        self.categorizer = categorizer
        self.textRecognizer = textRecognizer
        self.defaults = defaults
        self.imageBatchPaster = imageBatchPaster ?? ImageBatchPaster(board: resolvedStore.pasteboard)
        var savedAccent = AccentColor.defaultColor
        if let hex = defaults.string(forKey: Self.accentKey), let color = AccentColor(hex: hex) {
            savedAccent = color
        }
        accent = savedAccent
        categoryList = CategoryList.load(from: defaults)
        reordersHistory = defaults.bool(forKey: Self.reorderKey)
        savesImagesAsFiles = defaults.bool(forKey: Self.imageFilesKey)
        autoPaste = defaults.bool(forKey: Self.autoPasteKey)
        self.store?.reordersHistory = reordersHistory
        self.store?.savesImagesAsFiles = savesImagesAsFiles
        self.imageBatchPaster.onBoardWrite = { [weak self] in
            self?.store?.syncChangeCount()
        }
        reload()
        sortNext()
        recognizeNextImage()
    }

    func poll() {
        guard let store, !imageBatchPaster.isPasting else { return }
        let start = ProcessInfo.processInfo.systemUptime
        defer { recordDuration("clipboard_poll", since: start) }
        imageBatchPaster.clipboardChangedExternally()
        if store.poll() {
            imageBatchPaster.disarm()
            reload()
            sortNext()
            recognizeNextImage()
        }
    }

    func reload() {
        guard let store else { return }
        let start = ProcessInfo.processInfo.systemUptime
        defer { recordDuration("history_refresh", since: start) }
        let savedIDs = Set(store.savedEntries.map(\.id))
        categoriesAvailable = categorizer?.isAvailable ?? false
        var shownCategory = categoryID
        if !categoriesAvailable {
            shownCategory = nil
        }
        entries = store.filteredEntries(filter, savedOnly: showsSavedOnly, categoryID: shownCategory, query: query).map { entry in
            Clip(id: entry.id,
                 title: Clip.title(for: entry),
                 kind: entry.kind,
                 created: entry.created,
                 isSaved: savedIDs.contains(entry.id),
                 isHidden: entry.hiddenLabel != nil,
                 categoryName: categoryList.category(id: entry.categoryID)?.name)
        }
        if var picks = selection {
            let existing = Set(store.entries.map(\.id)).union(savedIDs)
            picks.keep(only: existing)
            if picks != selection {
                selection = picks
            }
        }
        if let hovered = hoveredImage, !entries.contains(where: { $0.id == hovered.clipID }) {
            hoveredImage = nil
        }
        if let focused = focusedClipID, entries.contains(where: { $0.id == focused }) {
            // Keep focus on the same clip while it remains visible.
        } else if keyboardFocusActive {
            focusedClipID = entries.first?.id
        } else {
            focusedClipID = nil
        }
        notice = store.error
    }

    func choose(_ clip: Clip) {
        guard let store, !isConfirmingSavedRemoval, !isPickingCategoryForClip, !isLabelingHiddenClip, !isSelecting else { return }
        let start = ProcessInfo.processInfo.systemUptime
        defer { recordDuration("clipboard_restore", since: start) }
        imageBatchPaster.disarm()
        let restored = store.choose(id: clip.id)
        reload()
        if restored {
            selected?()
        } else {
            NSSound.beep()
        }
    }

    func toggleSaved(_ clip: Clip) {
        guard let store, !isConfirmingSavedRemoval, !isPickingCategoryForClip, !isLabelingHiddenClip, !isSelecting else { return }
        let needsConfirmation = store.isSaved(id: clip.id) && !skipsSavedRemovalConfirmation
        if needsConfirmation {
            skipPendingRemovalConfirmation = false
            pendingSavedRemovalDeletesEntry = false
            pendingSavedRemovalID = clip.id
            removalRequested?()
            return
        }
        if !store.toggleSaved(id: clip.id) {
            NSSound.beep()
        }
        reload()
    }

    /// Deletes one clip from history (and from Saved if it is saved, confirming once per session first).
    func delete(_ clip: Clip) {
        guard let store, !isConfirmingSavedRemoval, !isPickingCategoryForClip, !isLabelingHiddenClip, !isSelecting else { return }
        if store.isSaved(id: clip.id) && !skipsSavedRemovalConfirmation {
            skipPendingRemovalConfirmation = false
            pendingSavedRemovalDeletesEntry = true
            pendingSavedRemovalID = clip.id
            removalRequested?()
            return
        }
        performDelete(id: clip.id, includingSaved: store.isSaved(id: clip.id))
    }

    private func performDelete(id: String, includingSaved: Bool) {
        guard let store else { return }
        let nextFocus = neighborIDAfterDeleting(id: id)
        if !store.delete(id: id, includingSaved: includingSaved) {
            NSSound.beep()
            return
        }
        imageCache.removeObject(forKey: id as NSString)
        previewCache.removeObject(forKey: id as NSString)
        if hoveredImage?.clipID == id {
            hoveredImage = nil
        }
        if expandedImage?.clipID == id {
            dismissImagePreviews()
        }
        if focusedClipID == id {
            focusedClipID = nextFocus
        }
        reload()
    }

    private func neighborIDAfterDeleting(id: String) -> String? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            return focusedClipID
        }
        if index + 1 < entries.count {
            return entries[index + 1].id
        }
        if index > 0 {
            return entries[index - 1].id
        }
        return nil
    }

    /// Yes or No on the confirmation. The checkbox counts for both answers.
    func finishSavedRemoval(remove: Bool) {
        guard let id = pendingSavedRemovalID, let store else { return }
        let deleteEntry = pendingSavedRemovalDeletesEntry
        skipsSavedRemovalConfirmation = skipPendingRemovalConfirmation
        cancelSavedRemoval()
        guard remove else { return }
        if deleteEntry {
            performDelete(id: id, includingSaved: true)
            return
        }
        guard store.isSaved(id: id) else { return }
        if !store.toggleSaved(id: id) {
            NSSound.beep()
        }
        reload()
    }

    func cancelSavedRemoval() {
        pendingSavedRemovalID = nil
        pendingSavedRemovalDeletesEntry = false
        skipPendingRemovalConfirmation = false
    }

    func clear() {
        guard let store else { return }
        store.clear()
        imageCache.removeAllObjects()
        previewCache.removeAllObjects()
        dismissImagePreviews()
        reload()
    }

    func thumbnail(_ clip: Clip) -> NSImage? {
        guard clip.kind == "Image", let store else { return nil }
        if clip.isHidden {
            return HiddenImageAsset.thumbnail
        }
        if let cached = imageCache.object(forKey: clip.id as NSString) {
            return cached
        }
        let start = ProcessInfo.processInfo.systemUptime
        defer { recordDuration("thumbnail_decode", since: start) }
        guard let data = store.entry(id: clip.id)?.imageData else { return nil }
        guard let image = Self.makeThumbnail(from: data, maxPixelSize: 200) else { return nil }
        let cost = Int(image.size.width * image.size.height * 4)
        imageCache.setObject(image, forKey: clip.id as NSString, cost: cost)
        return image
    }

    /// Higher-resolution image used for hover and expanded previews inside the panel.
    func previewImage(id: String) -> NSImage? {
        guard let store else { return nil }
        if store.entry(id: id)?.hiddenLabel != nil {
            return nil
        }
        if let cached = previewCache.object(forKey: id as NSString) {
            return cached
        }
        guard let data = store.entry(id: id)?.imageData else { return nil }
        guard let image = Self.makeThumbnail(from: data, maxPixelSize: 1080) else { return nil }
        let cost = Int(image.size.width * image.size.height * 4)
        previewCache.setObject(image, forKey: id as NSString, cost: cost)
        return image
    }

    static func makeThumbnail(from data: Data, maxPixelSize: Int) -> NSImage? {
        guard let image = makeSmallImage(from: data, maxPixelSize: maxPixelSize) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    /// ImageIO shrinks large screenshots while decoding, so the full image never loads.
    static func makeSmallImage(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    func resetAccent() {
        accent = .defaultColor
    }

    // MARK: Image previews

    func updateHoveredImage(clipID: String, cursor: CGPoint) {
        guard expandedImage == nil, !isSelecting, !holdsPanelOpen else { return }
        if store?.entry(id: clipID)?.hiddenLabel != nil {
            return
        }
        hoveredImage = HoveredImagePreview(clipID: clipID, cursor: cursor)
    }

    func clearHoveredImage(clipID: String) {
        if hoveredImage?.clipID == clipID {
            hoveredImage = nil
        }
    }

    func expandImage(clipID: String, sourceRect: CGRect) {
        guard !isSelecting, !holdsPanelOpen else { return }
        if store?.entry(id: clipID)?.hiddenLabel != nil {
            return
        }
        collapseTask?.cancel()
        collapseTask = nil
        // Drop hover preview immediately on click before growing the small thumbnail.
        hoveredImage = nil
        openMenu = nil
        isImageExpanded = false
        expandedImage = ExpandedImagePreview(clipID: clipID, sourceRect: sourceRect)
    }

    func collapseExpandedImage(animated: Bool = true) {
        collapseTask?.cancel()
        collapseTask = nil
        guard expandedImage != nil else { return }
        if !animated {
            isImageExpanded = false
            expandedImage = nil
            return
        }
        isImageExpanded = false
        collapseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.45))
            guard let self, !Task.isCancelled, !self.isImageExpanded else { return }
            self.expandedImage = nil
            self.collapseTask = nil
        }
    }

    /// Called when the collapse spring reaches rest so the overlay clears on the exact final frame.
    func finishCollapsingExpandedImage() {
        guard !isImageExpanded else { return }
        collapseTask?.cancel()
        collapseTask = nil
        expandedImage = nil
    }

    func dismissImagePreviews() {
        collapseTask?.cancel()
        collapseTask = nil
        hoveredImage = nil
        isImageExpanded = false
        expandedImage = nil
    }

    // MARK: Hidden label modal

    /// Eye button: opens the label modal when visible, or immediately reveals the original entry when hidden.
    func toggleHidden(_ clip: Clip) {
        guard let store, !isConfirmingSavedRemoval, !isPickingCategoryForClip, !isLabelingHiddenClip, !isSelecting else {
            return
        }
        if clip.isHidden {
            store.setHiddenLabel(nil, id: clip.id)
            reload()
            return
        }
        openMenu = nil
        dismissImagePreviews()
        hideLabelClipID = clip.id
        removalRequested?()
    }

    func closeHideLabelModal() {
        hideLabelClipID = nil
    }

    @discardableResult func confirmHide(label rawLabel: String, for clipID: String) -> String? {
        guard let store else { return nil }
        let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Label cannot be empty"
        }
        store.setHiddenLabel(trimmed, id: clipID)
        if hoveredImage?.clipID == clipID {
            hoveredImage = nil
        }
        if expandedImage?.clipID == clipID {
            dismissImagePreviews()
        }
        hideLabelClipID = nil
        reload()
        return nil
    }

    // MARK: Clip category modal

    var categoryPickerCurrentID: String? {
        guard let id = categoryPickerClipID else { return nil }
        return store?.entry(id: id)?.categoryID
    }

    func openCategoryPicker(for clip: Clip) {
        guard !isSelecting, !isConfirmingSavedRemoval, !isLabelingHiddenClip, categoryDraft == nil else { return }
        openMenu = nil
        dismissImagePreviews()
        categoryPickerClipID = clip.id
    }

    func closeCategoryPicker() {
        categoryPickerClipID = nil
    }

    func assignCategory(_ categoryID: String, to clipID: String) {
        guard let store, categoryList.ids.contains(categoryID) else { return }
        store.setCategory(categoryID, manual: true, id: clipID)
        categoryPickerClipID = nil
        reload()
    }

    /// Creates a new category, assigns it manually to this clip, and returns any validation problem.
    @discardableResult func createCategory(named rawName: String, for clipID: String) -> String? {
        var draft = CategoryDraft(categoryList)
        guard let newID = draft.add() else {
            return "At most \(ClipCategory.maxCount) categories allowed"
        }
        draft.rename(id: newID, to: rawName)
        if let problem = draft.problem {
            return problem
        }
        guard let list = draft.result else { return CategoryDraft.emptyNameProblem }
        categoryList = list
        list.save(to: defaults)
        store?.setCategory(newID, manual: true, id: clipID)
        categoryPickerClipID = nil
        sortEverythingAgain()
        reload()
        return nil
    }

    // MARK: Category tabs and menus

    /// nil chooses All.
    func selectCategory(_ id: String?) {
        openMenu = nil
        if categoryID != id {
            categoryID = id
        }
    }

    /// Tapping the open menu's button again closes it.
    func toggleMenu(_ menu: PanelMenu) {
        if openMenu == menu {
            openMenu = nil
        } else {
            openMenu = menu
        }
    }

    func editCategories() {
        openMenu = nil
        dismissImagePreviews()
        categoryDraft = CategoryDraft(categoryList)
    }

    func cancelCategoryDraft() {
        categoryDraft = nil
    }

    /// Done on the sheet. Adding or removing a category sorts non-manual clips again; a rename or move does not.
    func saveCategoryDraft() {
        guard let draft = categoryDraft, let list = draft.result else { return }
        let idsChanged = list.ids != categoryList.ids
        categoryList = list
        list.save(to: defaults)
        categoryDraft = nil
        if let categoryID, !list.ids.contains(categoryID) {
            self.categoryID = nil
        }
        if idsChanged {
            sortEverythingAgain()
        }
        reload()
    }

    // MARK: Select mode

    func toggleSelectMode() {
        if isSelecting {
            cancelSelection()
        } else {
            openMenu = nil
            dismissImagePreviews()
            selection = ClipSelection()
        }
    }

    func cancelSelection() {
        selection = nil
        showNote(nil)
    }

    func pick(_ clip: Clip) {
        guard var picks = selection else { return }
        let outcome = picks.toggle(id: clip.id, kind: clip.kind)
        selection = picks
        switch outcome {
        case .blocked(let note):
            showNote(note)
        case .picked, .unpicked:
            showNote(nil)
        }
    }

    /// Enters Select mode if needed and toggles this clip's pick.
    func togglePick(_ clip: Clip) {
        guard !isConfirmingSavedRemoval, !isPickingCategoryForClip, !isLabelingHiddenClip, categoryDraft == nil, expandedImage == nil else {
            return
        }
        if !isSelecting {
            openMenu = nil
            dismissImagePreviews()
            selection = ClipSelection()
        }
        pick(clip)
    }

    /// Click on a clip entry: Shift-click or Select mode toggles picks; plain click copies it.
    func handleRowClick(_ clip: Clip, shiftHeld: Bool) {
        if isSelecting || shiftHeld {
            togglePick(clip)
        } else {
            choose(clip)
        }
    }

    /// Done: text is joined with newlines into one paste; multiple images arm rapid sequential Cmd+V pasting.
    func finishSelection() {
        guard let store, let picks = selection, !picks.ids.isEmpty else { return }
        var copied = false
        if picks.group == .image {
            if picks.ids.count == 1 {
                imageBatchPaster.disarm()
                copied = store.choose(id: picks.ids[0])
            } else {
                var batch: [BatchImageClip] = []
                for id in picks.ids {
                    guard let entry = store.entry(id: id) else { continue }
                    let representations = store.imageRepresentations(for: entry)
                    if !representations.isEmpty {
                        batch.append(BatchImageClip(items: representations))
                    }
                }
                if batch.count > 1 {
                    copied = imageBatchPaster.arm(batch)
                    if copied {
                        store.markUsedInOrder(picks.ids)
                    }
                } else if batch.count == 1, let onlyID = picks.ids.first {
                    imageBatchPaster.disarm()
                    copied = store.choose(id: onlyID)
                }
            }
        } else {
            imageBatchPaster.disarm()
            var pieces: [String] = []
            for id in picks.ids {
                pieces.append(store.entry(id: id)?.plainText ?? "")
            }
            copied = store.chooseText(ClipSelection.join(pieces), from: picks.ids)
        }
        cancelSelection()
        reload()
        if copied {
            selected?()
        } else {
            NSSound.beep()
        }
    }

    private func showNote(_ note: String?) {
        noteTask?.cancel()
        noteTask = nil
        selectionNote = note
        guard note != nil else { return }
        let duration = noteDuration
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            if !Task.isCancelled {
                self?.selectionNote = nil
            }
        }
    }

    // MARK: Drag and drop

    func itemProvider(for clip: Clip) -> NSItemProvider? {
        guard let store, let entry = store.entry(id: clip.id) else { return nil }
        return ClipDrag.itemProvider(for: entry, imageFiles: store.imageFiles, savesImagesAsFiles: savesImagesAsFiles)
    }

    // MARK: Screenshot OCR

    /// Runs on-device Vision text recognition on image clips, newest first, one at a time.
    func recognizeNextImage() {
        guard let store, let recognizer = textRecognizer, ocrTask == nil else { return }
        while let entry = store.nextNeedingOCR() {
            guard let data = entry.imageData,
                  let image = Self.makeSmallImage(from: data, maxPixelSize: 1600) else {
                store.setRecognizedText("", id: entry.id)
                continue
            }
            let id = entry.id
            ocrTask = Task { [weak self] in
                let text = await recognizer.recognizeText(in: image) ?? ""
                self?.finishOCR(id: id, text: text)
            }
            return
        }
    }

    private func finishOCR(id: String, text: String) {
        ocrTask = nil
        guard let store else { return }
        store.setRecognizedText(text, id: id)
        if !query.isEmpty && !text.isEmpty {
            reload()
        }
        recognizeNextImage()
    }

    // MARK: Keyboard navigation

    var focusedClip: Clip? {
        guard let id = focusedClipID else { return nil }
        return entries.first { $0.id == id }
    }

    func focusFirstEntry() {
        keyboardFocusActive = true
        focusedClipID = entries.first?.id
    }

    func moveFocus(by delta: Int) {
        keyboardFocusActive = true
        guard !entries.isEmpty else {
            focusedClipID = nil
            return
        }
        guard let currentID = focusedClipID,
              let index = entries.firstIndex(where: { $0.id == currentID }) else {
            focusedClipID = entries.first?.id
            return
        }
        let next = max(0, min(entries.count - 1, index + delta))
        focusedClipID = entries[next].id
    }

    func stepFilter(by delta: Int) {
        keyboardFocusActive = true
        let all = ClipboardFilter.allCases
        guard let index = all.firstIndex(of: filter) else { return }
        let next = max(0, min(all.count - 1, index + delta))
        if all[next] != filter {
            filter = all[next]
            focusedClipID = entries.first?.id
        }
    }

    func stepCategory(by delta: Int) {
        keyboardFocusActive = true
        guard categoriesAvailable else { return }
        var options: [String?] = [nil]
        for category in categoryList.categories {
            options.append(category.id)
        }
        let index = options.firstIndex(of: categoryID) ?? 0
        let next = max(0, min(options.count - 1, index + delta))
        if options[next] != categoryID {
            selectCategory(options[next])
            focusedClipID = entries.first?.id
        }
    }

    func toggleSavedView() {
        keyboardFocusActive = true
        showsSavedOnly.toggle()
        focusedClipID = entries.first?.id
    }

    func toggleSavedFocusedClip() {
        keyboardFocusActive = true
        guard let clip = focusedClip ?? entries.first else { return }
        focusedClipID = clip.id
        toggleSaved(clip)
    }

    func deleteFocusedClip() {
        keyboardFocusActive = true
        guard let clip = focusedClip ?? entries.first else { return }
        focusedClipID = clip.id
        delete(clip)
    }

    func pickFocusedClip() {
        keyboardFocusActive = true
        guard !isConfirmingSavedRemoval, !isPickingCategoryForClip, !isLabelingHiddenClip, categoryDraft == nil, expandedImage == nil else {
            return
        }
        guard let clip = focusedClip ?? entries.first else { return }
        focusedClipID = clip.id
        togglePick(clip)
    }

    func confirmFocusedOrSelection() {
        if isSelecting {
            finishSelection()
            return
        }
        guard let clip = focusedClip ?? entries.first else { return }
        choose(clip)
    }

    func requestSearchFocus() {
        isSearchFocused = true
        focusSearchTrigger += 1
    }

    func clearSearchFocus() {
        isSearchFocused = false
        blurSearchTrigger += 1
    }

    /// The panel closed: menus, previews, and sheets go away; high-res preview images free their RAM.
    func panelClosed() {
        cancelSavedRemoval()
        closeCategoryPicker()
        closeHideLabelModal()
        dismissImagePreviews()
        previewCache.removeAllObjects()
        keyboardFocusActive = false
        focusedClipID = nil
        isSearchFocused = false
        isPickingAccent = false
        openMenu = nil
        categoryDraft = nil
    }

    func shutdown() {
        sortingTask?.cancel()
        sortingTask = nil
        ocrTask?.cancel()
        ocrTask = nil
        noteTask?.cancel()
        collapseTask?.cancel()
        imageBatchPaster.disarm()
        store?.shutdown()
        store = nil
    }

    func recordDuration(_ stage: String, since start: TimeInterval) {
        let duration = ProcessInfo.processInfo.systemUptime - start
        if duration >= 0.05 {
            slowWork?(stage, duration)
        }
    }
}
