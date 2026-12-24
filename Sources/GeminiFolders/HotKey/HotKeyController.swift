import AppKit
import Carbon
import Foundation

public struct HotKeyShortcut: Equatable, Codable, Sendable {
    public let keyCode: UInt32
    public let carbonModifiers: UInt32

    public static let defaultShortcut = HotKeyShortcut(keyCode: UInt32(kVK_ANSI_F), carbonModifiers: UInt32(controlKey | optionKey))

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode; self.carbonModifiers = carbonModifiers
    }

    public var isCocoaOptionFConflict: Bool {
        keyCode == UInt32(kVK_ANSI_F) && carbonModifiers == UInt32(optionKey)
    }

    public var displayString: String {
        var s = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { s += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { s += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { s += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { s += "⌘" }
        return s + Self.keyCodeToLabel(keyCode)
    }

    public static func from(event: NSEvent) -> HotKeyShortcut? {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        var carbon: UInt32 = 0
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        return carbon == 0 ? nil : HotKeyShortcut(keyCode: UInt32(event.keyCode), carbonModifiers: carbon)
    }

    public static func loadSaved() -> HotKeyShortcut {
        guard let data = UserDefaults.standard.data(forKey: "GeminiFolders.HotKeyShortcut"),
              let decoded = try? JSONDecoder().decode(HotKeyShortcut.self, from: data) else { return .defaultShortcut }
        return decoded
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: "GeminiFolders.HotKeyShortcut") }
    }

    private static func keyCodeToLabel(_ code: UInt32) -> String {
        let map: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F",
            kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
            kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R",
            kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
            kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
            kVK_Space: "Space", kVK_Return: "↵", kVK_Tab: "⇥", kVK_ANSI_Slash: "/", kVK_ANSI_Backslash: "\\",
            kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
        ]
        return map[Int(code)] ?? "Key(\(code))"
    }
}

@MainActor
public final class HotKeyController {
    private static let signature: OSType = 0x474D4644
    private static let hotKeyID: UInt32 = 1

    nonisolated(unsafe) private var eventHandlerRef: EventHandlerRef?
    nonisolated(unsafe) private var hotKeyRef: EventHotKeyRef?
    private(set) var shortcut: HotKeyShortcut
    private(set) var isMounted = false
    private var desiredMounted = false
    private(set) var isPausedForRecording = false
    private let onTrigger: @MainActor () -> Void

    public init(shortcut: HotKeyShortcut = .loadSaved(), onTrigger: @escaping @MainActor () -> Void) {
        self.shortcut = shortcut; self.onTrigger = onTrigger
        installHandler()
    }

    public func updateShortcut(_ newShortcut: HotKeyShortcut) {
        shortcut = newShortcut
        newShortcut.save()
        if isMounted { unmount(); mount() }
    }

    public func setPausedForRecording(_ paused: Bool) {
        isPausedForRecording = paused
        if paused { unmount() } else if desiredMounted { mount() }
    }

    public func setMounted(_ shouldMount: Bool) {
        desiredMounted = shouldMount
        (shouldMount && !isPausedForRecording) ? mount() : unmount()
    }

    public func mount() {
        guard !isMounted, !isPausedForRecording else { return }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        if RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
            hotKeyRef = ref; isMounted = true
        }
    }

    public func unmount() {
        if let ref = hotKeyRef { UnregisterEventHotKey(ref); hotKeyRef = nil }
        isMounted = false
    }

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var handler: EventHandlerRef?
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            guard let userData, let event else { return OSStatus(eventNotHandledErr) }
            var pressed = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard err == noErr, pressed.signature == HotKeyController.signature, pressed.id == HotKeyController.hotKeyID else {
                return OSStatus(eventNotHandledErr)
            }
            let controller = Unmanaged<HotKeyController>.fromOpaque(userData).takeUnretainedValue()
            MainActor.assumeIsolated { controller.onTrigger() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        if status == noErr { eventHandlerRef = handler }
    }

    public func teardown() {
        unmount()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    deinit {
        if let ref = hotKeyRef { UnregisterEventHotKey(ref) }
        if let handler = eventHandlerRef { RemoveEventHandler(handler) }
    }
}
