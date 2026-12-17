import Carbon
import Cocoa

@MainActor
final class HotKeyManager {
    static let shared = HotKeyManager()

    var onCaptureHotKey: (() -> Void)?
    var onTogglePanelHotKey: (() -> Void)?
    var onPinHotKey: (() -> Void)?

    private var hotKeyRefs: [EventHotKeyRef] = []
    private var eventHandlerRef: EventHandlerRef?

    private init() {}

    func registerDefaultHotKeys() {
        unregisterAll()

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return noErr }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr else { return err }

                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                MainActor.assumeIsolated {
                    switch hotKeyID.id {
                    case 1:
                        manager.onCaptureHotKey?()
                    case 2:
                        manager.onPinHotKey?()
                    case 3:
                        manager.onTogglePanelHotKey?()
                    default:
                        break
                    }
                }
                return noErr
            },
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandlerRef
        )

        guard status == noErr else { return }

        // F1 = kVK_F1 (0x7A), F2 = kVK_F2 (0x78), F3 = kVK_F3 (0x63)
        register(keyCode: UInt32(kVK_F1), modifiers: 0, id: 1)
        register(keyCode: UInt32(kVK_F3), modifiers: 0, id: 2)
        register(keyCode: UInt32(kVK_F2), modifiers: 0, id: 3)
    }

    private func register(keyCode: UInt32, modifiers: UInt32, id: UInt32) {
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D4B4C31), id: id) // "MKL1"
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRefs.append(ref)
        }
    }

    func unregisterAll() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }
}
