import Carbon.HIToolbox
import Foundation

/// What a keyboard layout types, the current one unless a test names another.
@MainActor
enum KeyboardLayout {
  /// The character on `keyCode` with or without Shift; nil when the layout has no Unicode data or types nothing there.
  static func character(_ keyCode: UInt16, shift: Bool,
                        in source: TISInputSource? = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue())
    -> String? {
    guard let source, let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
    let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    var deadKeys: UInt32 = 0
    var length = 0
    var characters = [UniChar](repeating: 0, count: 4)
    let status = data.withUnsafeBytes { buffer -> OSStatus in
      guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
      return UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown), shift ? UInt32((shiftKey >> 8) & 0xFF) : 0,
                            UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys,
                            characters.count, &length, &characters)
    }
    guard status == noErr, length > 0 else { return nil }
    return String(utf16CodeUnits: characters, count: length)
  }

  /// Whether `key` is typed with Shift and on no key without it, the keypad aside: "!" on a US layout, not on a French
  /// one. False for a letter, which is asked for in lower case.
  static func needsShift(_ key: String,
                         in source: TISInputSource? = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue())
    -> Bool {
    let codes = UInt16(0)...UInt16(kVK_ANSI_Grave)
    return codes.contains { character($0, shift: true, in: source) == key }
      && !codes.contains { character($0, shift: false, in: source) == key }
  }
}
