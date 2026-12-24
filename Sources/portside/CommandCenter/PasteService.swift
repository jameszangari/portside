import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Sends ⌘V to the app you are in, after Command Center closed. Needs
/// Accessibility; asked for only when a paste is picked. Refuses while a
/// password field has the keyboard.
@MainActor
enum PasteService {
    /// Time for the panel to go and the app's field to have the keyboard again.
    static let delay: TimeInterval = 0.12
    static let needsAccessibility = "Pasting needs Accessibility. Allow it in Settings > General > Permissions."

    static var unavailableReason: String? { AXIsProcessTrusted() ? nil : needsAccessibility }

    /// The text is already on the pasteboard.
    static func pasteSoon(completion: @escaping @MainActor () -> Void = {}) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated {
                defer { completion() }
                guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
                      NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                press(keyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
            }
        }
    }

    /// One key press, marked so Portside's own monitors can skip it.
    static func press(_ key: CGKeyCode, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { continue }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            event.post(tap: .cghidEventTap)
        }
    }

    nonisolated static let marker: Int64 = 0x5053_4844

    /// The key that types `character` on the current layout, so ⌘V is ⌘V on
    /// Dvorak and AZERTY too.
    static func keyCode(for character: Character) -> CGKeyCode? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buffer -> CGKeyCode? in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in UInt16(0)..<128 {
                var dead: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                // Command held: Dvorak - QWERTY ⌘ answers with its QWERTY keys.
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8), UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
                if status == noErr, length == 1, String(utf16CodeUnits: chars, count: 1) == String(character) { return CGKeyCode(code) }
            }
            return nil
        }
    }
}
