import Foundation
import HeadlessCore
import IOKit.ps

/// The power source as the battery guard sees it, and its change notifications.
public protocol PowerSourcing: AnyObject {
    func current() -> PowerState
    /// Calls `handler` on the current run loop whenever the power source or battery level changes.
    func observe(_ handler: @escaping () -> Void)
    /// The internal battery's charge, on mains or battery; nil with no battery (`battery_percent`).
    func batteryPercent() -> Int?
    /// Whether the Mac has an internal battery; unknown when the power source list cannot be read.
    func batteryPresence() -> Presence
}

public extension PowerSourcing {
    func batteryPercent() -> Int? {
        if case .battery(let p) = current() { return p }
        return nil
    }
}

/// One power source entry as IOPS reports it, reduced to what decides `PowerState`. Pure, so it is tested.
public struct PowerSourceDescription: Equatable, Sendable {
    public let isInternalBattery: Bool
    public let currentCapacity: Int?
    public let maxCapacity: Int?

    public init(isInternalBattery: Bool, currentCapacity: Int?, maxCapacity: Int?) {
        self.isInternalBattery = isInternalBattery
        self.currentCapacity = currentCapacity
        self.maxCapacity = maxCapacity
    }

    /// The internal battery's charge whatever the providing source; nil with no battery or no reading.
    public static func batteryPercent(sources: [PowerSourceDescription]) -> Int? {
        guard let b = sources.first(where: \.isInternalBattery), let cur = b.currentCapacity else { return nil }
        let maxCap = b.maxCapacity ?? 100
        let pct = maxCap > 0 ? Int((Double(cur) * 100 / Double(maxCap)).rounded()) : cur
        return min(max(pct, 0), 100)
    }

    /// `providing` is `IOPSGetProvidingPowerSourceType` (`"AC Power"` / `"Battery Power"`).
    public static func powerState(providing: String?, sources: [PowerSourceDescription]) -> PowerState {
        guard sources.contains(where: \.isInternalBattery) else { return .noBattery }
        guard providing == kIOPSBatteryPowerValue else { return .mains }
        guard let pct = batteryPercent(sources: sources) else { return .mains }
        return .battery(percent: pct)
    }
}

/// The real adapter over IOKit power sources.
public final class PowerSource: PowerSourcing {
    private var handlers: [() -> Void] = []
    private var source: CFRunLoopSource?

    public init() {}

    public func current() -> PowerState {
        let (providing, descs) = read()
        // An unreadable list stays `.noBattery` here, so the battery guard is unchanged.
        return PowerSourceDescription.powerState(providing: providing, sources: descs ?? [])
    }

    public func batteryPercent() -> Int? {
        PowerSourceDescription.batteryPercent(sources: read().1 ?? [])
    }

    public func batteryPresence() -> Presence {
        HeadlessCore.batteryPresence(hasInternalBattery: read().1.map { $0.contains(where: \.isInternalBattery) })
    }

    /// The list is nil when `IOPSCopyPowerSourcesInfo` or `IOPSCopyPowerSourcesList` fails.
    private func read() -> (String?, [PowerSourceDescription]?) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return (nil, nil) }
        let providing = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?
        guard let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return (providing, nil)
        }
        let descs = list.compactMap { ps -> PowerSourceDescription? in
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any]
            else { return nil }
            return PowerSourceDescription(
                isInternalBattery: (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                currentCapacity: d[kIOPSCurrentCapacityKey] as? Int,
                maxCapacity: d[kIOPSMaxCapacityKey] as? Int)
        }
        return (providing, descs)
    }

    public func observe(_ handler: @escaping () -> Void) {
        handlers.append(handler)
        guard source == nil else { return }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let me = Unmanaged<PowerSource>.fromOpaque(ctx).takeUnretainedValue()
            me.handlers.forEach { $0() }
        }, ctx)?.takeRetainedValue() else { return }
        source = src
        CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .defaultMode)
    }

    deinit {
        if let source { CFRunLoopSourceInvalidate(source) }
    }
}
