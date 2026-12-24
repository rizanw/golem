import CoreGraphics
import Foundation
import GolemCore
import IOKit
import IOKit.hid
import IOKit.hidsystem

/// The key mapping of the built-in keyboard, behind a protocol so `InputProtection` is testable.
protocol KeyboardMapping: AnyObject {
    /// The mapping now in effect, empty when there is none; nil when the Mac has no built-in keyboard.
    func read() -> [KeyMapping]?
    func write(_ mapping: [KeyMapping]) -> Bool
    /// Returns once no key is down, or after a short limit.
    func waitForKeysUp()
}

/// The mapping that silences a keyboard: every key produces nothing.
enum KeyboardLock {
    static let nothing: UInt64 = 0x7_0000_0000
    private static let keyboardPage: UInt64 = 0x7_0000_0000
    /// Apple's vendor page 0xFF, usage 3: the fn (Globe) key.
    private static let fn: UInt64 = 0xFF_0000_0003

    /// Every key of the HID keyboard page, from A (0x04) to right Command (0xE7), and fn.
    static let mapping: [KeyMapping] =
        ((0x04...0xE7).map { keyboardPage | UInt64($0) } + [fn]).map { KeyMapping(from: $0, to: nothing) }

    /// True when all letters produce nothing. It does not compare the whole table, so a lock left by
    /// another version of the agent is recognised too, and never taken for the owner's own mapping.
    static func isLock(_ m: [KeyMapping]) -> Bool {
        let silent = Set(m.filter { $0.to == nothing }.map(\.from))
        return (0x04...0x1D).allSatisfy { silent.contains(keyboardPage | UInt64($0)) }
    }
}

/// Sets `UserKeyMapping` (what `hidutil` sets) on the built-in keyboard's own HID service. It is per device, so
/// external keyboards are not affected, and unlike seizing a keyboard it does not need root.
/// The mapping stays after this process ends, until it is changed or the Mac restarts.
final class SystemKeyboardMapping: KeyboardMapping {
    private static let property = "UserKeyMapping"
    /// Caps Lock can read as down while it is only switched on.
    private static let capsLock: CGKeyCode = 57

    /// A new client each time, so a keyboard that was re-enumerated after wake is found.
    /// The Touch Bar's virtual keyboard is left out.
    private func withServices<T>(_ body: ([IOHIDServiceClient]) -> T) -> T {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        let all = (IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient]) ?? []
        let keyboards = all.filter { s in
            IOHIDServiceClientConformsTo(s, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Keyboard)) != 0
                && isBuiltInInput(builtIn: IOHIDServiceClientCopyProperty(s, kIOHIDBuiltInKey as CFString) as? Bool,
                                  usagePage: kHIDPage_GenericDesktop, usage: kHIDUsage_GD_Keyboard)
                && !isTouchBar(product: IOHIDServiceClientCopyProperty(s, kIOHIDProductKey as CFString) as? String)
        }
        return withExtendedLifetime(client) { body(keyboards) }
    }

    func read() -> [KeyMapping]? {
        withServices { services in
            guard let s = services.first else { return nil }
            let raw = IOHIDServiceClientCopyProperty(s, Self.property as CFString) as? [[String: NSNumber]] ?? []
            return raw.compactMap {
                guard let from = $0[kIOHIDKeyboardModifierMappingSrcKey], let to = $0[kIOHIDKeyboardModifierMappingDstKey] else { return nil }
                return KeyMapping(from: from.uint64Value, to: to.uint64Value)
            }
        }
    }

    func write(_ mapping: [KeyMapping]) -> Bool {
        let value = mapping.map {
            [kIOHIDKeyboardModifierMappingSrcKey: NSNumber(value: $0.from), kIOHIDKeyboardModifierMappingDstKey: NSNumber(value: $0.to)]
        } as CFArray
        return withServices { services in
            var ok = !services.isEmpty
            for s in services where !IOHIDServiceClientSetProperty(s, Self.property as CFString, value) { ok = false }
            return ok
        }
    }

    /// Locking between a key's press and its release could hide the release and leave the key repeating,
    /// e.g. the Return that ran `golem on`. The limit covers a closed lid resting on a key.
    func waitForKeysUp() {
        for _ in 0..<100 {
            let down = (CGKeyCode(0)..<128).contains {
                $0 != Self.capsLock && CGEventSource.keyState(.hidSystemState, key: $0)
            }
            if !down { return }
            usleep(20_000)
        }
    }
}
