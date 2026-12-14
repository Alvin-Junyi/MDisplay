import Carbon.HIToolbox
import Foundation

/// A user may opt in to a pair of shortcuts if their keyboard has no brightness
/// keys. Only these exact combinations are registered. There is no typing monitor.
enum BrightnessShortcutPair: String, CaseIterable, Codable {
    case off, optionCommand, shiftOptionCommand

    var title: String {
        switch self {
        case .off: return "Off"
        case .optionCommand: return "⌥⌘↓  /  ⌥⌘↑"
        case .shiftOptionCommand: return "⇧⌥⌘↓  /  ⇧⌥⌘↑"
        }
    }
    var modifiers: UInt32 {
        switch self {
        case .off: return 0
        case .optionCommand: return UInt32(optionKey | cmdKey)
        case .shiftOptionCommand: return UInt32(shiftKey | optionKey | cmdKey)
        }
    }
}

/// Each registration returns a release action. If the second arrow is taken,
/// release the first and leave the previous pair working.
@MainActor
final class BrightnessShortcuts {
    typealias Register = (_ key: UInt32, _ modifiers: UInt32, _ action: @escaping () -> Void) -> (() -> Void)?
    private let register: Register
    private var release: [() -> Void] = []
    private(set) var active: BrightnessShortcutPair = .off

    init(register: Register? = nil) {
        self.register = register ?? { key, modifiers, action in
            guard let binding = ArrowBinding(key: key, modifiers: modifiers, action: action) else { return nil }
            return { binding.release() }
        }
    }

    func select(_ pair: BrightnessShortcutPair, press: @escaping (Int) -> Void) -> Bool {
        if pair == active { return true }
        if pair == .off { stop(); return true }
        guard let down = register(UInt32(kVK_DownArrow), pair.modifiers, { press(-1) }) else { return false }
        guard let up = register(UInt32(kVK_UpArrow), pair.modifiers, { press(1) }) else {
            down()
            return false
        }
        stop()
        release = [down, up]
        active = pair
        return true
    }

    func stop() {
        release.forEach { $0() }
        release.removeAll()
        active = .off
    }
}

private func arrowPressed(_ next: EventHandlerCallRef?, _ event: EventRef?,
                          _ context: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let context, Thread.isMainThread else { return OSStatus(eventNotHandledErr) }
    var identifier = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
    guard status == noErr else { return OSStatus(eventNotHandledErr) }
    return MainActor.assumeIsolated {
        let owner = Unmanaged<ArrowBinding>.fromOpaque(context).takeUnretainedValue()
        guard identifier.signature == owner.identifier.signature, identifier.id == owner.identifier.id else {
            return OSStatus(eventNotHandledErr)
        }
        owner.action()
        return noErr
    }
}

@MainActor
private final class ArrowBinding {
    let identifier: EventHotKeyID
    let action: () -> Void
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init?(key: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        guard modifiers != 0, let target = GetApplicationEventTarget() else { return nil }
        var list: Unmanaged<CFArray>?
        if CopySymbolicHotKeys(&list) == noErr, let items = list?.takeRetainedValue() as? [[String: Any]],
           items.contains(where: {
               ($0["kHISymbolicHotKeyEnabled"] as? Bool) == true &&
               ($0["kHISymbolicHotKeyCode"] as? NSNumber)?.uint32Value == key &&
               ($0["kHISymbolicHotKeyModifiers"] as? NSNumber)?.uint32Value == modifiers
           }) { return nil }
        self.action = action
        identifier = EventHotKeyID(signature: 0x4D447370, id: (modifiers << 8) | key)
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        guard InstallEventHandler(target, arrowPressed, 1, &type, Unmanaged.passUnretained(self).toOpaque(),
                                  &handler) == noErr else { return nil }
        guard RegisterEventHotKey(key, modifiers, identifier, target, OptionBits(kEventHotKeyExclusive),
                                  &reference) == noErr else { release(); return nil }
    }

    func release() {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
        reference = nil
        handler = nil
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}
