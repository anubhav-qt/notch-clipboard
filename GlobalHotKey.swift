import Carbon.HIToolbox

/// Registers a global macOS shortcut using Carbon so it works in every app with zero idle CPU.
@MainActor final class GlobalHotKey {
    nonisolated static let slashKeyCode = UInt32(kVK_ANSI_Slash)
    nonisolated static let commandModifiers = UInt32(cmdKey)
    nonisolated private static let signature: OSType = 0x4E434248 // 'NCBH'

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var action: (() -> Void)?

    @discardableResult func start(
        keyCode: UInt32 = GlobalHotKey.slashKeyCode,
        modifiers: UInt32 = GlobalHotKey.commandModifiers,
        onPress: @escaping () -> Void
    ) -> Bool {
        stop()
        action = onPress

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.eventCallback,
            1,
            &eventSpec,
            selfPointer,
            &handlerRef
        )
        guard installStatus == noErr else {
            stop()
            return false
        }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: 1)
        let registerStatus = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard registerStatus == noErr else {
            stop()
            return false
        }
        return true
    }

    func stop() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
        action = nil
    }

    private func handlePressed(_ event: EventRef?) -> OSStatus {
        guard let event else { return OSStatus(eventNotHandledErr) }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr, hotKeyID.signature == Self.signature, hotKeyID.id == 1 else {
            return OSStatus(eventNotHandledErr)
        }
        action?()
        return noErr
    }

    private static let eventCallback: EventHandlerUPP = { _, event, userData in
        guard let userData else { return OSStatus(eventNotHandledErr) }
        let hotkey = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
        return MainActor.assumeIsolated {
            hotkey.handlePressed(event)
        }
    }
}
