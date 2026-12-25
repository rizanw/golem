import Foundation
import IOKit.hid
import GolemCore

/// Opens and closes the built-in input devices, behind a protocol so `InputProtection` is testable.
protocol InputSeizing: AnyObject {
    /// Input Monitoring granted to this app.
    func permitted() -> Bool
    /// Seizes every built-in keyboard and trackpad, now and as they appear.
    /// A device macOS already holds exclusively is skipped and named in `refused`; on any other
    /// failure everything is released and the error thrown.
    func seize() throws -> SeizeResult
    func release()
}

struct SeizeResult: Equatable {
    var held: Int
    /// Kinds ("keyboard", "trackpad", "Touch Bar") of built-in devices macOS refused
    /// (`kIOReturnExclusiveAccess`, `kIOReturnNotPrivileged`).
    var refused: Set<String> = []
    /// Kinds of the devices held. One part can have several devices: the trackpad's pointer device is
    /// refused while another of its devices is held, which still silences it.
    var heldKinds: Set<String> = []
    /// Parts with no device held: these still work.
    var notLocked: Set<String> { refused.subtracting(heldKinds) }
}

enum InputError: Error, Equatable, CustomStringConvertible {
    case permissionMissing
    /// `device` names the refusing interface: registry ID and primary usage page/usage.
    case openFailed(IOReturn, device: String = "")
    /// macOS refused every built-in device (`kIOReturnNotPrivileged` / `kIOReturnExclusiveAccess`) and the
    /// keyboard could not be locked by key mapping either.
    case notAllowedByMacOS

    var description: String {
        switch self {
        case .permissionMissing: "permission missing, run golem check"
        case .notAllowedByMacOS: "macOS does not allow locking the built-in keyboard and trackpad"
        case .openFailed(let r, let device):
            "could not seize built-in input (IOReturn 0x\(String(UInt32(bitPattern: r), radix: 16))\(device.isEmpty ? "" : " on \(device)"))"
        }
    }
}

/// A device is seized only when its `Built-In` property is true and it is a keyboard,
/// keypad, mouse, pointer or touchpad. A missing `Built-In` property never matches, so external
/// USB and Bluetooth devices are never opened.
func isBuiltInInput(builtIn: Bool?, usagePage: Int, usage: Int) -> Bool {
    guard builtIn == true else { return false }
    switch (usagePage, usage) {
    case (kHIDPage_GenericDesktop, kHIDUsage_GD_Keyboard),
         (kHIDPage_GenericDesktop, kHIDUsage_GD_Keypad),
         (kHIDPage_GenericDesktop, kHIDUsage_GD_Mouse),
         (kHIDPage_GenericDesktop, kHIDUsage_GD_Pointer),
         (kHIDPage_Digitizer, kHIDUsage_Dig_TouchPad):
        return true
    default:
        return false
    }
}

/// The Touch Bar's touch sensor: a touchscreen whose Apple multitouch driver says it is built in. The HID device
/// itself has neither a `Built-In` property nor a product name. An external touchscreen has no such driver.
func isTouchBarSensor(multitouchBuiltIn: Bool?, usagePage: Int, usage: Int) -> Bool {
    multitouchBuiltIn == true && usagePage == kHIDPage_Digitizer && usage == kHIDUsage_Dig_TouchScreen
}

/// The Touch Bar's virtual keyboard, which macOS does not let the agent seize.
func isTouchBar(product: String?) -> Bool {
    (product ?? "").replacingOccurrences(of: " ", with: "").localizedCaseInsensitiveContains("TouchBar")
}

/// Silences the built-in keyboard and trackpad. Devices are seized where macOS allows it; closing them restores
/// them, and if the agent dies the kernel closes them. macOS lets only root seize a keyboard, so the
/// keyboard is locked by mapping its keys to nothing instead. That mapping outlives the agent, so the
/// owner's own mapping is captured first and the daemon stores it, as for the display and the mic.
/// The Touch Bar is silenced through its touch sensor, which feeds its virtual keyboard and all its buttons.
final class InputProtection: ProtectionDriver {
    let seizer: InputSeizing
    let keyboard: KeyboardMapping
    private var original: [KeyMapping]?

    init(seizer: InputSeizing = HIDSeizer(), keyboard: KeyboardMapping = SystemKeyboardMapping()) {
        self.seizer = seizer
        self.keyboard = keyboard
    }

    /// Never nil on a Mac with a built-in keyboard, even without a mapping: only a stored snapshot makes a
    /// later agent, or `golem uninstall`, unlock a keyboard this agent left locked.
    func capture() -> Snapshot? {
        if original == nil, let now = keyboard.read() {
            original = KeyboardLock.isLock(now) ? [] : now
        }
        return original.map { .input(keys: $0) }
    }

    func engage() throws {
        do {
            guard seizer.permitted() else { throw InputError.permissionMissing }
            let r = try seizer.seize()
            let keyboardLocked = r.heldKinds.contains("keyboard") || lockKeyboard()
            if r.held == 0, !keyboardLocked {
                throw r.refused.isEmpty ? NothingToEngage.noBuiltInDevice : InputError.notAllowedByMacOS
            }
            var open = r.notLocked
            if keyboardLocked { open.remove("keyboard") }
            if !open.isEmpty { throw NothingToEngage("\(open.sorted().joined(separator: " and ")) held by macOS, not locked") }
        } catch let n as NothingToEngage {
            throw n
        } catch {
            // Reported as not applied, so nothing may stay locked.
            unlockKeyboard(original)
            seizer.release()
            throw error
        }
    }

    func restore(_ s: Snapshot?) {
        var keys = original
        if case .input(let k)? = s { keys = k }
        // Empty after a failed `engage` in an agent that had not seen the stored mapping.
        if let keys, !keys.isEmpty, keyboard.read() == [] { _ = keyboard.write(keys) }
        unlockKeyboard(keys)
        seizer.release()
        if !restorePending { original = nil }
    }

    /// The keyboard did not take its old mapping back; the daemon then keeps the snapshot for a retry.
    var restorePending: Bool { keyboard.read().map(KeyboardLock.isLock) ?? false }

    private func lockKeyboard() -> Bool {
        guard let now = keyboard.read() else { return false }
        if KeyboardLock.isLock(now) { return true }
        if original == nil { original = now }
        keyboard.waitForKeysUp()
        guard keyboard.write(KeyboardLock.mapping), let after = keyboard.read() else { return false }
        return KeyboardLock.isLock(after)
    }

    /// Writes only while the mapping is the lock, so a mapping the owner set meanwhile is never overwritten.
    private func unlockKeyboard(_ keys: [KeyMapping]?) {
        guard restorePending else { return }
        _ = keyboard.write(keys ?? [])
    }
}

/// `IOHIDManager` enumeration with each built-in device opened with `kIOHIDOptionsTypeSeizeDevice`.
/// A built-in device that appears while engaged (re-enumerated after wake) is seized as it arrives.
final class HIDSeizer: InputSeizing, @unchecked Sendable {
    private let manager: IOHIDManager
    private let queue = DispatchQueue(label: "golem-agent.input")
    // Read and written only on `queue`.
    private var seized: Set<IOHIDDevice> = []
    private var engaged = false
    private let seizeOption = IOOptionBits(kIOHIDOptionsTypeSeizeDevice)

    init() {
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let pairs = [(kHIDPage_GenericDesktop, kHIDUsage_GD_Keyboard), (kHIDPage_GenericDesktop, kHIDUsage_GD_Keypad),
                     (kHIDPage_GenericDesktop, kHIDUsage_GD_Mouse), (kHIDPage_GenericDesktop, kHIDUsage_GD_Pointer),
                     (kHIDPage_Digitizer, kHIDUsage_Dig_TouchPad), (kHIDPage_Digitizer, kHIDUsage_Dig_TouchScreen)]
        let matching = pairs.map { [kIOHIDDeviceUsagePageKey: $0.0, kIOHIDDeviceUsageKey: $0.1] as [String: Int] }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            Unmanaged<HIDSeizer>.fromOpaque(ctx).takeUnretainedValue().arrived(device)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            Unmanaged<HIDSeizer>.fromOpaque(ctx).takeUnretainedValue().removed(device)
        }, ctx)
        IOHIDManagerSetDispatchQueue(manager, queue)
        // Enumerates only; devices are opened one by one in `seize`.
        IOHIDManagerActivate(manager)
    }

    deinit {
        queue.sync { closeAll() }
        IOHIDManagerCancel(manager)
    }

    func permitted() -> Bool { Self.accessGranted() }

    static func accessGranted() -> Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    /// Adds the agent to Input Monitoring in System Settings. Called once at start.
    static func requestAccess() {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    func seize() throws -> SeizeResult {
        try queue.sync {
            engaged = true
            var refused: Set<String> = []
            let all = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
            for d in all where Self.shouldSeize(d) && !seized.contains(d) {
                let r = IOHIDDeviceOpen(d, seizeOption)
                // The Touch Bar is an extra: no failure on its sensor may undo the rest of the lock.
                if r == kIOReturnExclusiveAccess || r == kIOReturnNotPrivileged || (r != kIOReturnSuccess && Self.isTouchBarSensor(d)) {
                    refused.insert(kind(d))
                    continue
                }
                guard r == kIOReturnSuccess else {
                    closeAll()
                    engaged = false
                    throw r == kIOReturnNotPermitted ? InputError.permissionMissing : InputError.openFailed(r, device: describe(d))
                }
                seized.insert(d)
            }
            return SeizeResult(held: seized.count, refused: refused, heldKinds: Set(seized.map(kind)))
        }
    }

    func release() {
        queue.sync {
            engaged = false
            closeAll()
        }
    }

    private func closeAll() {
        for d in seized { IOHIDDeviceClose(d, seizeOption) }
        seized.removeAll()
    }

    private func kind(_ d: IOHIDDevice) -> String {
        if Self.isTouchBarSensor(d) || isTouchBar(product: IOHIDDeviceGetProperty(d, kIOHIDProductKey as CFString) as? String) { return "Touch Bar" }
        let page = (IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? -1
        let usage = (IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsageKey as CFString) as? Int) ?? -1
        let keys = page == kHIDPage_GenericDesktop && (usage == kHIDUsage_GD_Keyboard || usage == kHIDUsage_GD_Keypad)
        return keys ? "keyboard" : "trackpad"
    }

    private func describe(_ d: IOHIDDevice) -> String {
        var id: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(d), &id)
        let page = (IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? -1
        let usage = (IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsageKey as CFString) as? Int) ?? -1
        return "0x\(String(id, radix: 16)) usage \(page)/\(usage)"
    }

    private static func shouldSeize(_ d: IOHIDDevice) -> Bool { isBuiltIn(d) || isTouchBarSensor(d) }

    /// Reads `MT Built-In` from the multitouch driver, which sits below the HID device in the registry.
    static func isTouchBarSensor(_ d: IOHIDDevice) -> Bool {
        let page = (IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? -1
        let usage = (IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsageKey as CFString) as? Int) ?? -1
        let builtIn = IORegistryEntrySearchCFProperty(IOHIDDeviceGetService(d), kIOServicePlane, "MT Built-In" as CFString,
                                                      kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively)) as? Bool
        return golem_agent.isTouchBarSensor(multitouchBuiltIn: builtIn, usagePage: page, usage: usage)
    }

    /// `isBuiltInInput` over the device's primary usage and every usage pair; `HardwareReader` uses it too.
    static func isBuiltIn(_ d: IOHIDDevice) -> Bool {
        let builtIn = IOHIDDeviceGetProperty(d, kIOHIDBuiltInKey as CFString) as? Bool
        var pairs = (IOHIDDeviceGetProperty(d, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]]) ?? []
        pairs.append([kIOHIDDeviceUsagePageKey: (IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? -1,
                      kIOHIDDeviceUsageKey: (IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsageKey as CFString) as? Int) ?? -1])
        return pairs.contains {
            isBuiltInInput(builtIn: builtIn, usagePage: $0[kIOHIDDeviceUsagePageKey] ?? -1, usage: $0[kIOHIDDeviceUsageKey] ?? -1)
        }
    }

    // Callbacks run on `queue`.
    private func arrived(_ d: IOHIDDevice) {
        guard engaged, Self.shouldSeize(d), !seized.contains(d) else { return }
        if IOHIDDeviceOpen(d, seizeOption) == kIOReturnSuccess { seized.insert(d) }
    }

    private func removed(_ d: IOHIDDevice) {
        seized.remove(d)
    }
}
