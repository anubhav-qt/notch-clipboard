import AppKit
import ApplicationServices

/// One selected image clip ready to be written to the clipboard in sequence.
struct BatchImageClip {
    let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]
}

/// Sends a synthetic Cmd+V keystroke. Swapped out in unit tests.
protocol PasteKeyPoster {
    func postCommandV(tag: Int64)
}

struct SystemPasteKeyPoster: PasteKeyPoster {
    static let vKeyCode: CGKeyCode = 9

    func postCommandV(tag: Int64) {
        let source = CGEventSource(stateID: .privateState)
        let keyCode = Self.vKeyCode
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.setIntegerValueField(.eventSourceUserData, value: tag)
        up.setIntegerValueField(.eventSourceUserData, value: tag)
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }
}

/// Watches global Cmd+V while a multi-image batch is armed. Swapped out in unit tests.
@MainActor protocol PasteKeyInterceptor: AnyObject {
    func start(onCommandV: @escaping () -> Bool) -> Bool
    func stop()
}

/// Intercepts real Cmd+V presses via a session CGEventTap, ignoring our own synthetic events.
@MainActor final class SystemPasteKeyInterceptor: PasteKeyInterceptor {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var handler: (() -> Bool)?
    let syntheticTag: Int64

    init(syntheticTag: Int64) {
        self.syntheticTag = syntheticTag
    }

    func start(onCommandV: @escaping () -> Bool) -> Bool {
        stop()
        handler = onCommandV
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.callback,
            userInfo: selfPointer
        ) else {
            handler = nil
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        return true
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
        eventTap = nil
        runLoopSource = nil
        handler = nil
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == syntheticTag {
            return Unmanaged.passUnretained(event)
        }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard keyCode == Int64(SystemPasteKeyPoster.vKeyCode) else {
            return Unmanaged.passUnretained(event)
        }
        let relevant: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        guard event.flags.intersection(relevant) == .maskCommand else {
            return Unmanaged.passUnretained(event)
        }
        // Swallow auto-repeat while armed so holding Cmd+V never floods the queue.
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return nil
        }
        if handler?() == true {
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private static let callback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let interceptor = Unmanaged<SystemPasteKeyInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
        return MainActor.assumeIsolated {
            interceptor.handleEvent(type: type, event: event)
        }
    }
}

/// Supplies pasteboard bytes lazily so we know the exact moment the target app reads each image.
private final class LazyImageProvider: NSObject, NSPasteboardItemDataProvider {
    private let dataByType: [NSPasteboard.PasteboardType: Data]
    private let onProvided: () -> Void

    init(representations: [(type: NSPasteboard.PasteboardType, data: Data)], onProvided: @escaping () -> Void) {
        var map: [NSPasteboard.PasteboardType: Data] = [:]
        for representation in representations {
            map[representation.type] = representation.data
        }
        dataByType = map
        self.onProvided = onProvided
        super.init()
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if let data = dataByType[type] {
            item.setData(data, forType: type)
        }
        onProvided()
    }
}

/// Rapidly pastes multiple selected images one by one whenever the user presses Cmd+V,
/// repeating as many times as needed until something new is copied.
@MainActor final class ImageBatchPaster {
    static let accessibilityPromptedKey = "accessibilityPrompted"
    static let syntheticEventTag: Int64 = 0x4E434250

    private let board: NSPasteboard
    private let poster: PasteKeyPoster
    private let interceptor: PasteKeyInterceptor
    private var clips: [BatchImageClip] = []
    private var armedChangeCount: Int?
    private var activeProviders: [LazyImageProvider] = []
    private var pasteTask: Task<Void, Never>?
    private var sequenceID = 0
    private var onReadTick: (() -> Void)?

    /// Timing knobs (short defaults for crisp pasting; tests can shrink them further).
    var settleAfterRead: TimeInterval = 0.045
    var maxWaitAfterRead: TimeInterval = 0.14
    var fallbackStepTimeout: TimeInterval = 0.16
    var restoreDelay: TimeInterval = 0.07

    /// Called right after writing to the pasteboard so ClipboardStore skips re-capturing it.
    var onBoardWrite: (() -> Void)?
    /// Returns false when Notch Clipboard's own panel owns focus so Cmd+V inside search stays normal.
    var shouldIntercept: () -> Bool = { true }

    private(set) var isPasting = false
    var isArmed: Bool { !clips.isEmpty }
    var armedCount: Int { clips.count }

    init(
        board: NSPasteboard = .general,
        poster: PasteKeyPoster = SystemPasteKeyPoster(),
        interceptor: PasteKeyInterceptor? = nil
    ) {
        self.board = board
        self.poster = poster
        self.interceptor = interceptor ?? SystemPasteKeyInterceptor(syntheticTag: Self.syntheticEventTag)
    }

    /// Asks macOS for Accessibility permission once on a fresh install, never again later.
    static func requestAccessibilityOnceIfNeeded(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: accessibilityPromptedKey) else { return }
        defaults.set(true, forKey: accessibilityPromptedKey)
        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
    }

    /// Arms a multi-image batch in selection order and puts image 1 on the clipboard right away.
    @discardableResult func arm(_ newClips: [BatchImageClip]) -> Bool {
        disarm()
        guard newClips.count > 1 else { return false }
        guard writeEager(newClips[0]) else { return false }
        clips = newClips
        armedChangeCount = board.changeCount
        _ = interceptor.start { [weak self] in
            self?.handleCommandV() ?? false
        }
        return true
    }

    /// Clears the armed batch and turns off the global key tap so idle cost stays zero.
    func disarm() {
        sequenceID += 1
        pasteTask?.cancel()
        pasteTask = nil
        isPasting = false
        clips.removeAll()
        armedChangeCount = nil
        activeProviders.removeAll()
        onReadTick = nil
        interceptor.stop()
    }

    /// Called when the clipboard changes externally. Keeps the batch armed during our own writes.
    func clipboardChangedExternally() {
        guard isArmed && !isPasting else { return }
        if board.changeCount != armedChangeCount {
            disarm()
        }
    }

    /// Handles a real Cmd+V press. Returns true when swallowed to drive the multi-image sequence.
    func handleCommandV() -> Bool {
        guard isArmed else { return false }
        if !shouldIntercept() {
            return false
        }
        if isPasting {
            return true
        }
        // If the user copied something new before the periodic poll ran, disarm and pass Cmd+V through.
        if board.changeCount != armedChangeCount {
            disarm()
            return false
        }
        startPasteSequence()
        return true
    }

    /// Runs the armed multi-image batch right away (used when Auto-paste is enabled).
    /// Keeps the batch armed afterward so manual Cmd+V still repeats until something new is copied.
    @discardableResult func pasteArmedBatchNow() -> Bool {
        guard isArmed else { return false }
        if isPasting {
            return true
        }
        if board.changeCount != armedChangeCount {
            disarm()
            return false
        }
        startPasteSequence()
        return true
    }

    /// Sends one synthetic Cmd+V for single-clip and joined-text auto-paste.
    func postSinglePaste() {
        poster.postCommandV(tag: Self.syntheticEventTag)
    }

    private func startPasteSequence() {
        sequenceID += 1
        let currentSequence = sequenceID
        let batch = clips
        isPasting = true
        pasteTask = Task { [weak self] in
            guard let self else { return }
            await self.runSequence(batch, sequence: currentSequence)
        }
    }

    private func runSequence(_ batch: [BatchImageClip], sequence: Int) async {
        defer {
            if sequenceID == sequence {
                isPasting = false
                pasteTask = nil
                onReadTick = nil
            }
        }
        for clip in batch {
            guard !Task.isCancelled && isArmed && sequenceID == sequence else { return }
            if board.changeCount != armedChangeCount {
                disarm()
                return
            }
            var readCount = 0
            var lastReadAt: TimeInterval = 0
            onReadTick = {
                readCount += 1
                lastReadAt = ProcessInfo.processInfo.systemUptime
            }
            guard writeLazy(clip) else { return }
            poster.postCommandV(tag: Self.syntheticEventTag)
            await waitForRead(
                readCount: { readCount },
                lastReadAt: { lastReadAt },
                sequence: sequence
            )
            onReadTick = nil
        }
        // Let the last image finish landing, then put image 1 back so Cmd+V works again.
        if restoreDelay > 0 {
            try? await Task.sleep(for: .seconds(restoreDelay))
        }
        guard !Task.isCancelled && isArmed && sequenceID == sequence else { return }
        if board.changeCount == armedChangeCount, let first = batch.first {
            _ = writeEager(first)
        }
    }

    /// Waits until the target app reads this image and briefly settles, or falls back after a short timeout.
    private func waitForRead(
        readCount: () -> Int,
        lastReadAt: () -> TimeInterval,
        sequence: Int
    ) async {
        let start = ProcessInfo.processInfo.systemUptime
        var firstReadAt: TimeInterval?
        let pollStep: TimeInterval = 0.008
        while !Task.isCancelled && isArmed && sequenceID == sequence {
            let now = ProcessInfo.processInfo.systemUptime
            if readCount() > 0 {
                if firstReadAt == nil {
                    firstReadAt = now
                }
                let settled = (now - lastReadAt()) >= settleAfterRead
                let reachedCap = (now - (firstReadAt ?? now)) >= maxWaitAfterRead
                if settled || reachedCap {
                    return
                }
            } else if (now - start) >= fallbackStepTimeout {
                return
            }
            try? await Task.sleep(for: .seconds(pollStep))
        }
    }

    private func writeEager(_ clip: BatchImageClip) -> Bool {
        activeProviders.removeAll()
        var items: [NSPasteboardItem] = []
        for representations in clip.items {
            let item = NSPasteboardItem()
            for representation in representations {
                item.setData(representation.data, forType: representation.type)
            }
            items.append(item)
        }
        return commit(items)
    }

    private func writeLazy(_ clip: BatchImageClip) -> Bool {
        var providers: [LazyImageProvider] = []
        var items: [NSPasteboardItem] = []
        for representations in clip.items {
            let provider = LazyImageProvider(representations: representations) { [weak self] in
                DispatchQueue.main.async {
                    self?.onReadTick?()
                }
            }
            let item = NSPasteboardItem()
            item.setDataProvider(provider, forTypes: representations.map(\.type))
            providers.append(provider)
            items.append(item)
        }
        // Keep strong references to providers while they sit on the pasteboard.
        activeProviders = providers
        return commit(items)
    }

    private func commit(_ items: [NSPasteboardItem]) -> Bool {
        guard !items.isEmpty else { return false }
        board.clearContents()
        guard board.writeObjects(items) else { return false }
        armedChangeCount = board.changeCount
        onBoardWrite?()
        return true
    }
}
