import Foundation
import CoreGraphics
import IOKit.hid
import HeadlessCore

/// The raw device reads behind `HardwareReader`, behind a protocol so the classification is testable.
protocol HardwareSources {
    /// `CGDisplayIsBuiltin` for each online display; nil when the display list cannot be read.
    func onlineDisplaysBuiltIn() -> [Bool]?
    /// How many HID devices match `isBuiltInInput`; nil when the HID manager fails to open or activate.
    func builtInInputCount() -> Int?
    /// The built-in mic as CoreAudio reports it.
    func builtInMic() -> Presence
}

/// Reads the built-in display, input and mic for `agent_hello`. A failed read is unknown,
/// never absent.
struct HardwareReader {
    /// The HID manager is opened without `kIOHIDOptionsTypeSeizeDevice`, so reading never takes a device
    /// away from its user.
    static let hidOpenOptions = IOOptionBits(kIOHIDOptionsTypeNone)

    let sources: HardwareSources
    init(sources: HardwareSources = SystemHardwareSources()) { self.sources = sources }

    func read() -> AgentHardware {
        AgentHardware(builtInDisplay: Self.displayPresence(sources.onlineDisplaysBuiltIn()),
                      builtInInput: Self.inputPresence(sources.builtInInputCount()),
                      builtInMic: sources.builtInMic())
    }

    static func displayPresence(_ builtIns: [Bool]?) -> Presence {
        guard let builtIns else { return .unknown }
        return builtIns.contains(true) ? .present : .absent
    }

    static func inputPresence(_ count: Int?) -> Presence {
        guard let count else { return .unknown }
        return count > 0 ? .present : .absent
    }
}

/// The real reads: CoreGraphics, a non-seizing `IOHIDManager` and CoreAudio.
struct SystemHardwareSources: HardwareSources {
    func onlineDisplaysBuiltIn() -> [Bool]? {
        var n: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &n) == .success else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(max(n, 1)))
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &n) == .success else { return nil }
        return ids.prefix(Int(n)).map { CGDisplayIsBuiltin($0) != 0 }
    }

    func builtInInputCount() -> Int? {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let pairs = [(kHIDPage_GenericDesktop, kHIDUsage_GD_Keyboard), (kHIDPage_GenericDesktop, kHIDUsage_GD_Keypad),
                     (kHIDPage_GenericDesktop, kHIDUsage_GD_Mouse), (kHIDPage_GenericDesktop, kHIDUsage_GD_Pointer),
                     (kHIDPage_Digitizer, kHIDUsage_Dig_TouchPad)]
        let matching = pairs.map { [kIOHIDDeviceUsagePageKey: $0.0, kIOHIDDeviceUsageKey: $0.1] as [String: Int] }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)
        guard IOHIDManagerOpen(manager, HardwareReader.hidOpenOptions) == kIOReturnSuccess else {
            IOHIDManagerClose(manager, HardwareReader.hidOpenOptions)
            return nil
        }
        defer { IOHIDManagerClose(manager, HardwareReader.hidOpenOptions) }
        let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
        // The same predicate input protection seizes by, so presence and protection agree.
        return devices.filter(HIDSeizer.isBuiltIn).count
    }

    func builtInMic() -> Presence { CoreAudioMic().builtInInputPresence() }
}
