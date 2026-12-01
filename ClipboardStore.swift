import AppKit
import CryptoKit

let clipboardDataDirectory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Notch Clipboard", isDirectory: true)

/// Top-left content type assigned automatically by Apple Intelligence.
enum ClipContentType: String, CaseIterable, Equatable {
    case text = "Text"
    case urls = "URLs"
    case numbers = "Numbers"
    case images = "Images"
}

struct ClipboardRepresentation {
    let type: String
    let data: Data
}
struct ClipboardItem {
    let representations: [ClipboardRepresentation]
}
struct ClipboardEntry {
    let id: String
    var created: Double
    let source: String
    let label: String
    let kind: String
    let items: [ClipboardItem]
    /// The id of the category this clip was sorted into, `ClipCategory.noneID`, or nil while unsorted.
    var categoryID: String?
    /// True when the user picked this clip's category by hand so auto-sorting keeps it.
    var isManualCategory = false
    /// Top-left type from Apple Intelligence (Text, URLs, Numbers, Images), or nil until sorted.
    var contentType: ClipContentType?
    /// A short name the on-device model wrote for an image.
    var title: String?
    /// Text found inside an image by Vision OCR; nil while unread, empty when none was found.
    var recognizedText: String?
    /// Optional user label shown in place of sensitive text or images while hidden.
    var hiddenLabel: String?
    var propertyList: [String: Any] {
        var rawItems: [[[String: Any]]] = []
        for item in items {
            var rawItem: [[String: Any]] = []
            for representation in item.representations {
                rawItem.append(["uti": representation.type, "data": representation.data])
            }
            rawItems.append(rawItem)
        }
        var list: [String: Any] = ["id": id, "created": Int64(created), "source": source, "label": label, "kind": kind, "items": rawItems]
        if let categoryID {
            list["category"] = categoryID
        }
        if isManualCategory {
            list["manualCategory"] = true
        }
        if let contentType {
            list["contentType"] = contentType.rawValue
        }
        if let title {
            list["title"] = title
        }
        if let recognizedText {
            list["recognizedText"] = recognizedText
        }
        if let hiddenLabel {
            list["hiddenLabel"] = hiddenLabel
        }
        return list
    }
    init?(propertyList: [String: Any]) {
        guard let id = propertyList["id"] as? String,
              let created = propertyList["created"] as? NSNumber,
              let source = propertyList["source"] as? String,
              let label = propertyList["label"] as? String,
              let kind = propertyList["kind"] as? String,
              let rawItems = propertyList["items"] as? [[[String: Any]]] else { return nil }
        var items: [ClipboardItem] = []
        for rawItem in rawItems {
            var representations: [ClipboardRepresentation] = []
            for representation in rawItem {
                guard let type = representation["uti"] as? String, let data = representation["data"] as? Data else { return nil }
                representations.append(ClipboardRepresentation(type: type, data: data))
            }
            items.append(ClipboardItem(representations: representations))
        }
        self.id = id
        self.created = created.doubleValue
        self.source = source
        self.label = label
        self.kind = kind
        self.items = items
        if let storedCategory = propertyList["category"] as? String {
            categoryID = ClipCategory.id(fromStored: storedCategory)
        }
        isManualCategory = (propertyList["manualCategory"] as? Bool) ?? false
        if let storedType = propertyList["contentType"] as? String {
            contentType = ClipContentType(rawValue: storedType)
        }
        if kind == "Image" && contentType == nil {
            contentType = .images
        }
        title = propertyList["title"] as? String
        recognizedText = propertyList["recognizedText"] as? String
        hiddenLabel = propertyList["hiddenLabel"] as? String
    }
    init(items: [ClipboardItem], source: String) {
        self.items = items
        self.source = source
        created = Date().timeIntervalSince1970
        var digest = SHA256()
        for item in items {
            var count = UInt64(item.representations.count).littleEndian
            withUnsafeBytes(of: &count) { digest.update(data: $0) }
            for representation in item.representations {
                let name = Data(representation.type.utf8)
                var nameCount = UInt64(name.count).littleEndian
                var dataCount = UInt64(representation.data.count).littleEndian
                withUnsafeBytes(of: &nameCount) { digest.update(data: $0) }
                digest.update(data: name)
                withUnsafeBytes(of: &dataCount) { digest.update(data: $0) }
                digest.update(data: representation.data)
            }
        }
        id = digest.finalize().map { String(format: "%02x", $0) }.joined()
        let representations = items.flatMap(\.representations)
        let types = Set(representations.map(\.type))
        func text(_ type: String) -> String? {
            guard let data = representations.first(where: { $0.type == type })?.data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        if types.contains("public.file-url") || types.contains("NSFilenamesPboardType") {
            kind = "Files"
            label = text("public.file-url").flatMap { URL(string: $0)?.lastPathComponent } ?? "Copied files"
        } else if !types.isDisjoint(with: ["public.png", "public.tiff", "public.jpeg", "public.heic"]) {
            kind = "Image"
            label = "Copied image / screenshot"
            contentType = .images
        } else if types.contains("com.adobe.pdf") {
            kind = "PDF"
            label = "Copied PDF"
        } else {
            kind = types.contains("public.url") ? "Link" : "Text"
            label = text("public.utf8-plain-text") ?? text("public.url") ?? "Rich text"
        }
    }
    /// The top-left tab this clip belongs to. Uses Apple Intelligence's answer once ready.
    var effectiveContentType: ClipContentType? {
        if let contentType {
            return contentType
        }
        switch kind {
        case "Image":
            return .images
        case "Link":
            return .urls
        case "Text":
            return .text
        default:
            return nil
        }
    }
    var needsContentType: Bool {
        contentType == nil && (kind == "Text" || kind == "Link")
    }
    func matches(_ query: String) -> Bool {
        if query.isEmpty {
            return true
        }
        if let hiddenLabel {
            return hiddenLabel.localizedCaseInsensitiveContains(query)
        }
        if let title, title.localizedCaseInsensitiveContains(query) {
            return true
        }
        if let recognizedText, !recognizedText.isEmpty, recognizedText.localizedCaseInsensitiveContains(query) {
            return true
        }
        return label.localizedCaseInsensitiveContains(query)
            || source.localizedCaseInsensitiveContains(query) || kind.localizedCaseInsensitiveContains(query)
    }
    /// The words of a text clip, for joining several clips into one paste.
    var plainText: String? {
        let representations = items.flatMap(\.representations)
        for type in ["public.utf8-plain-text", "public.url"] {
            if let match = representations.first(where: { $0.type == type }) {
                return String(data: match.data, encoding: .utf8)
            }
        }
        if let rtf = representations.first(where: { $0.type == "public.rtf" }) {
            return NSAttributedString(rtf: rtf.data, documentAttributes: nil)?.string
        }
        return nil
    }
    var imageData: Data? {
        let representations = items.flatMap(\.representations)
        for type in ["public.png", "public.jpeg", "public.heic", "public.tiff"] {
            if let match = representations.first(where: { $0.type == type }) {
                return match.data
            }
        }
        return nil
    }
    var firstFileURL: URL? {
        let representations = items.flatMap(\.representations)
        guard let match = representations.first(where: { $0.type == "public.file-url" }),
              let raw = String(data: match.data, encoding: .utf8) else {
            return nil
        }
        return URL(string: raw)
    }
    var firstWebURL: URL? {
        let representations = items.flatMap(\.representations)
        if let match = representations.first(where: { $0.type == "public.url" }),
           let raw = String(data: match.data, encoding: .utf8),
           let url = URL(string: raw) {
            return url
        }
        if effectiveContentType == .urls,
           let raw = plainText?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: raw),
           url.scheme != nil {
            return url
        }
        return nil
    }
}

private final class StorageStatus: @unchecked Sendable {
    private let lock = NSLock()
    private var message: String?
    func set(_ value: String?) {
        lock.withLock { message = value }
    }
    func get() -> String? {
        lock.withLock { message }
    }
}

enum ClipboardFilter: String, CaseIterable {
    case all = "All", text = "Text", urls = "URLs", numbers = "Numbers", images = "Images"
}

@MainActor final class ClipboardStore {
    private(set) var entries: [ClipboardEntry] = []
    private(set) var savedEntries: [ClipboardEntry] = []
    private(set) var notice: String?
    private var changeCount: Int
    private let board: NSPasteboard
    private let file: URL
    private let writer = DispatchQueue(label: "local.notchclipboard.persistence", qos: .utility)
    private let storageStatus = StorageStatus()
    /// The last image file problem; cleared once an image file is written again.
    private let imageStatus = StorageStatus()
    private var pendingWrite: DispatchWorkItem?
    private var savingAvailable = true
    /// Off: a clip already in this session's history keeps its place when copied again.
    var reordersHistory = false
    /// On: copied images are also written as PNG files, and picking one pastes that file.
    var savesImagesAsFiles = false
    let imageFiles: ImageFiles
    static let supportedTypes: Set<String> = [
        "public.utf8-plain-text", "public.utf16-plain-text", "public.url", "public.file-url",
        "public.png", "public.tiff", "public.jpeg", "public.heic", "public.html", "public.rtf",
        "com.apple.flat-rtfd", "com.adobe.pdf", "NSFilenamesPboardType"
    ]
    static let maxCaptureBytes = 64 * 1024 * 1024
    static let excludedTypes: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword", "com.typeit4me.clipping"
    ]
    init(board: NSPasteboard = .general, file: URL = clipboardDataDirectory.appendingPathComponent("saved.plist"),
         imageFolder: URL = ImageFiles.defaultFolder) {
        self.board = board
        self.file = file
        imageFiles = ImageFiles(folder: imageFolder)
        changeCount = board.changeCount
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if FileManager.default.fileExists(atPath: file.path) {
                let data = try Data(contentsOf: file)
                guard let raw = try PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                for value in raw {
                    guard let entry = ClipboardEntry(propertyList: value) else { throw CocoaError(.fileReadCorruptFile) }
                    savedEntries.append(entry)
                }
            }
        } catch {
            // Keep capturing this session, and preserve an unreadable saved file for recovery.
            savedEntries.removeAll()
            savingAvailable = false
            storageStatus.set("Saved items could not be opened: \(error.localizedDescription)")
        }
    }
    var error: String? { storageStatus.get() ?? imageStatus.get() ?? notice }
    var pasteboard: NSPasteboard { board }
    func entry(id: String) -> ClipboardEntry? {
        entries.first { $0.id == id } ?? savedEntries.first { $0.id == id }
    }
    func isSaved(id: String) -> Bool { savedEntries.contains { $0.id == id } }
    func filteredEntries(_ filter: ClipboardFilter, savedOnly: Bool = false, categoryID: String? = nil, query: String = "") -> [ClipboardEntry] {
        let base = savedOnly ? savedEntries : entries
        let candidates: [ClipboardEntry]
        switch filter {
        case .all:
            candidates = base
        case .text:
            candidates = base.filter { $0.effectiveContentType == .text }
        case .urls:
            candidates = base.filter { $0.effectiveContentType == .urls }
        case .numbers:
            candidates = base.filter { $0.effectiveContentType == .numbers }
        case .images:
            candidates = base.filter { $0.effectiveContentType == .images }
        }
        var matches: [ClipboardEntry] = []
        for entry in candidates {
            if let categoryID, entry.categoryID != categoryID {
                continue
            }
            if entry.matches(query) {
                matches.append(entry)
            }
        }
        return matches
    }
    /// The newest clip that still needs sorting or a content type. A category that no longer exists counts as none yet.
    func nextUnsorted(validIDs: Set<String>) -> ClipboardEntry? {
        func needsSort(_ entry: ClipboardEntry) -> Bool {
            if entry.needsContentType {
                return true
            }
            guard let categoryID = entry.categoryID else { return true }
            return categoryID != ClipCategory.noneID && !validIDs.contains(categoryID)
        }
        for entry in entries where needsSort(entry) {
            return entry
        }
        for entry in savedEntries where needsSort(entry) {
            return entry
        }
        return nil
    }
    /// Stores a sorting answer. Manual categories and existing image titles are kept.
    func setCategory(_ categoryID: String, contentType: ClipContentType? = nil, title: String? = nil, manual: Bool = false, id: String) {
        func update(_ entry: inout ClipboardEntry) {
            if manual {
                entry.categoryID = categoryID
                entry.isManualCategory = true
            } else if !entry.isManualCategory || entry.categoryID == nil {
                entry.categoryID = categoryID
            }
            if let contentType, entry.kind == "Text" || entry.kind == "Link" || entry.kind == "Image" {
                entry.contentType = contentType
            }
            if entry.title == nil {
                entry.title = title
            }
        }
        if let index = entries.firstIndex(where: { $0.id == id }) {
            update(&entries[index])
        }
        if let index = savedEntries.firstIndex(where: { $0.id == id }) {
            update(&savedEntries[index])
            save()
        }
    }
    /// The newest image clip that has not had Vision OCR run yet.
    func nextNeedingOCR() -> ClipboardEntry? {
        for entry in entries where entry.kind == "Image" && entry.recognizedText == nil {
            return entry
        }
        for entry in savedEntries where entry.kind == "Image" && entry.recognizedText == nil {
            return entry
        }
        return nil
    }
    /// Stores Vision OCR text for an image clip (empty string marks no text found).
    func setRecognizedText(_ text: String, id: String) {
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].recognizedText = text
        }
        if let index = savedEntries.firstIndex(where: { $0.id == id }) {
            savedEntries[index].recognizedText = text
            save()
        }
    }
    /// Sets or clears the user's hidden label on one clip. Original clipboard items are untouched.
    func setHiddenLabel(_ label: String?, id: String) {
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].hiddenLabel = label
        }
        if let index = savedEntries.firstIndex(where: { $0.id == id }) {
            savedEntries[index].hiddenLabel = label
            save()
        }
    }
    /// Deletes one entry from history, and optionally from Saved too.
    @discardableResult func delete(id: String, includingSaved: Bool) -> Bool {
        let oldHistoryCount = entries.count
        entries.removeAll { $0.id == id }
        var removed = entries.count != oldHistoryCount
        if includingSaved && isSaved(id: id) {
            if !savingAvailable {
                return false
            }
            savedEntries.removeAll { $0.id == id }
            save()
            removed = true
        }
        return removed
    }
    /// Forgets auto-sorted categories so clips are sorted again. Manual picks, content types, and titles stay.
    func resetCategories(validIDs: Set<String> = []) {
        func reset(_ entry: inout ClipboardEntry) {
            if entry.isManualCategory {
                if let current = entry.categoryID, validIDs.contains(current) {
                    return
                }
                entry.isManualCategory = false
            }
            entry.categoryID = nil
        }
        for index in entries.indices {
            reset(&entries[index])
        }
        for index in savedEntries.indices {
            reset(&savedEntries[index])
        }
        if !savedEntries.isEmpty {
            save()
        }
    }
    @discardableResult func toggleSaved(id: String) -> Bool {
        guard savingAvailable else { return false }
        if isSaved(id: id) {
            savedEntries.removeAll { $0.id == id }
        } else {
            guard let entry = entry(id: id) else { return false }
            savedEntries.insert(entry, at: 0)
        }
        save()
        return true
    }
    @discardableResult func poll() -> Bool {
        let current = board.changeCount
        guard current != changeCount else { return false }
        changeCount = current
        if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny {
            notice = "Allow Notch Clipboard in System Settings → Privacy & Security → Paste from Other Apps."
            return true
        }
        guard let items = Self.read(board), current == board.changeCount else { return false }
        let source = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Application"
        let entry = ClipboardEntry(items: items, source: source)
        if isSaved(id: entry.id) {
            let hadNotice = notice != nil
            notice = nil
            return hadNotice
        }
        insert(entry)
        notice = nil
        if savesImagesAsFiles && entry.kind == "Image" {
            writeImageFilesLater(entry)
        }
        return true
    }
    @discardableResult func choose(id: String) -> Bool {
        guard let entry = entry(id: id) else { return false }
        guard write(pasteboardItems(for: entry)) else { return false }
        markUsed(id: id)
        return true
    }
    /// Puts several clips on the clipboard at once, in this order, as separate items.
    @discardableResult func chooseAll(ids: [String]) -> Bool {
        var items: [NSPasteboardItem] = []
        for id in ids {
            guard let entry = entry(id: id) else { return false }
            items += pasteboardItems(for: entry)
        }
        guard !items.isEmpty, write(items) else { return false }
        markUsedInOrder(ids)
        return true
    }
    /// Puts one joined string on the clipboard. The clips it came from count as used.
    @discardableResult func chooseText(_ text: String, from ids: [String]) -> Bool {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        guard write([item]) else { return false }
        markUsedInOrder(ids)
        return true
    }
    /// The first id ends up on top when history is reordered.
    func markUsedInOrder(_ ids: [String]) {
        for id in ids.reversed() {
            markUsed(id: id)
        }
    }
    /// Keeps the store's change count in sync after an internal write, so poll skips it.
    func syncChangeCount() {
        changeCount = board.changeCount
    }
    /// Moves a used non-saved clip up when reordering is on. Saved clips stay out of recent history.
    private func markUsed(id: String) {
        if isSaved(id: id) {
            return
        }
        guard var entry = entry(id: id) else { return }
        entry.created = Date().timeIntervalSince1970
        insert(entry)
    }
    private func write(_ items: [NSPasteboardItem]) -> Bool {
        board.clearContents()
        guard board.writeObjects(items) else {
            notice = "macOS could not restore this clipboard item."
            return false
        }
        // The store wrote this itself, so the next poll must not capture it again.
        changeCount = board.changeCount
        notice = nil
        return true
    }
    /// The clip as clipboard items. With image files on, each picture also carries its PNG file,
    /// so it pastes as a file in Finder and upload boxes and as a picture everywhere else.
    func pasteboardItems(for entry: ClipboardEntry) -> [NSPasteboardItem] {
        let files = imageFilesForPasting(entry)
        var items: [NSPasteboardItem] = []
        for (index, value) in entry.items.enumerated() {
            let item = NSPasteboardItem()
            if index < files.count, let file = files[index] {
                item.setString(file.absoluteString, forType: .fileURL)
            }
            for representation in value.representations {
                item.setData(representation.data, forType: NSPasteboard.PasteboardType(representation.type))
            }
            items.append(item)
        }
        return items
    }
    /// The raw representation dictionaries for one image entry, including its PNG file URL when enabled.
    func imageRepresentations(for entry: ClipboardEntry) -> [[(type: NSPasteboard.PasteboardType, data: Data)]] {
        let files = imageFilesForPasting(entry)
        var result: [[(type: NSPasteboard.PasteboardType, data: Data)]] = []
        for (index, value) in entry.items.enumerated() {
            var reps: [(type: NSPasteboard.PasteboardType, data: Data)] = []
            if index < files.count, let file = files[index], let fileData = file.absoluteString.data(using: .utf8) {
                reps.append((.fileURL, fileData))
            }
            for representation in value.representations {
                reps.append((NSPasteboard.PasteboardType(representation.type), representation.data))
            }
            if !reps.isEmpty {
                result.append(reps)
            }
        }
        return result
    }
    /// The PNG files for an image clip, written now if missing. Empty when the setting is off,
    /// the clip is not an image, or a file cannot be written; the picture still pastes then.
    private func imageFilesForPasting(_ entry: ClipboardEntry) -> [URL?] {
        guard savesImagesAsFiles && entry.kind == "Image" else { return [] }
        do {
            let files = try imageFiles.write(entry)
            imageStatus.set(nil)
            return files
        } catch {
            imageStatus.set("The image file could not be saved, so it pasted as a picture: \(error.localizedDescription)")
            return []
        }
    }
    /// Writes a new image's files off the main thread, so copying stays instant.
    private func writeImageFilesLater(_ entry: ClipboardEntry) {
        let imageFiles = imageFiles
        let status = imageStatus
        writer.async {
            do {
                try imageFiles.write(entry)
                status.set(nil)
            } catch {
                status.set("The image file could not be saved: \(error.localizedDescription)")
            }
        }
    }
    func clear() { entries.removeAll() }
    func shutdown() { writer.sync {} }
    /// Copying the same content again keeps its category and title.
    /// Saved clips never re-enter recent history, and without reordering an existing clip keeps its place.
    private func insert(_ entry: ClipboardEntry) {
        if isSaved(id: entry.id) {
            return
        }
        if !reordersHistory && entries.contains(where: { $0.id == entry.id }) {
            return
        }
        var newEntry = entry
        if let known = self.entry(id: entry.id) {
            if newEntry.categoryID == nil {
                newEntry.categoryID = known.categoryID
                newEntry.isManualCategory = known.isManualCategory
            }
            if newEntry.contentType == nil {
                newEntry.contentType = known.contentType
            }
            if newEntry.title == nil {
                newEntry.title = known.title
            }
            if newEntry.recognizedText == nil {
                newEntry.recognizedText = known.recognizedText
            }
            if newEntry.hiddenLabel == nil {
                newEntry.hiddenLabel = known.hiddenLabel
            }
        }
        entries.removeAll { $0.id == entry.id }
        entries.insert(newEntry, at: 0)
    }
    private func save() {
        pendingWrite?.cancel()
        let snapshot = savedEntries
        let file = file
        let status = storageStatus
        let task = DispatchWorkItem {
            do {
                let value = snapshot.map(\.propertyList)
                let data = try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
                try data.write(to: file, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                status.set(nil)
            } catch { status.set("Saved items could not be written: \(error.localizedDescription)") }
        }
        pendingWrite = task
        writer.async(execute: task)
    }
    static func read(_ board: NSPasteboard) -> [ClipboardItem]? {
        guard let native = board.pasteboardItems, !native.isEmpty else { return nil }
        // Password managers mark secrets as concealed or transient. Never record those.
        for item in native {
            let types = Set(item.types.map(\.rawValue))
            if !types.isDisjoint(with: excludedTypes) {
                return nil
            }
        }
        var items: [ClipboardItem] = []
        var bytes = 0
        for item in native {
            var representations: [ClipboardRepresentation] = []
            for type in item.types.sorted(by: { $0.rawValue < $1.rawValue }) where supportedTypes.contains(type.rawValue) {
                guard let data = item.data(forType: type) else { continue }
                bytes += data.count
                if bytes > maxCaptureBytes {
                    return nil
                }
                representations.append(ClipboardRepresentation(type: type.rawValue, data: data))
            }
            if !representations.isEmpty {
                items.append(ClipboardItem(representations: representations))
            }
        }
        return items.isEmpty ? nil : items
    }
}
