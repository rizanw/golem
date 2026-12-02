import Darwin
import Foundation
import IOKit

/// The machine figures of the status report. Each is nil when it cannot be read.
public struct SystemSample: Equatable, Sendable {
    public var batteryHealthPercent: Int?
    public var batteryCycles: Int?
    public var cpuLoadPercent: Double?
    public var memoryUsedBytes: UInt64?
    public var memoryTotalBytes: UInt64?
    public var temperatureC: Double?
    public var thermalState: String

    public init(batteryHealthPercent: Int? = nil, batteryCycles: Int? = nil, cpuLoadPercent: Double? = nil,
                memoryUsedBytes: UInt64? = nil, memoryTotalBytes: UInt64? = nil, temperatureC: Double? = nil,
                thermalState: String = "nominal") {
        self.batteryHealthPercent = batteryHealthPercent
        self.batteryCycles = batteryCycles
        self.cpuLoadPercent = cpuLoadPercent
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.temperatureC = temperatureC
        self.thermalState = thermalState
    }
}

public protocol SystemStatsProviding: AnyObject {
    func sample() -> SystemSample
}

/// Pure helpers, tested without the hardware.
public enum SystemStatsMath {
    /// Battery health as macOS shows "Maximum Capacity": full-charge capacity over design capacity.
    public static func batteryHealth(_ props: [String: Any]) -> Int? {
        let data = props["BatteryData"] as? [String: Any] ?? [:]
        func int(_ k: String) -> Int? { (props[k] as? Int) ?? (data[k] as? Int) }
        guard let design = int("DesignCapacity"), design > 0,
              let full = int("NominalChargeCapacity") ?? int("AppleRawMaxCapacity") else { return nil }
        return min(max(Int((Double(full) * 100 / Double(design)).rounded()), 0), 100)
    }

    /// Busy share of CPU ticks between two `HOST_CPU_LOAD_INFO` samples (user, system, idle, nice).
    public static func cpuLoad(from a: [UInt64], to b: [UInt64]) -> Double? {
        guard a.count == 4, b.count == 4 else { return nil }
        let d = zip(a, b).map { $1 &- $0 }
        let total = d.reduce(0, +)
        guard total > 0 else { return nil }
        let busy = d[0] + d[1] + d[3]
        return (Double(busy) * 1000 / Double(total)).rounded() / 10
    }

    /// The hottest plausible reading, preferring SoC/CPU die sensors when any are named.
    public static func hottest(_ readings: [(name: String, celsius: Double)]) -> Double? {
        let valid = readings.filter { $0.celsius > 0 && $0.celsius < 150 }
        let soc = valid.filter { r in ["tdie", "SOC", "CPU", "GPU", "PMU"].contains { r.name.contains($0) } }
        return (soc.isEmpty ? valid : soc).map(\.celsius).max()
    }

    public static func thermalStateName(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}

/// The real adapter: `AppleSmartBattery`, `host_statistics`, `host_statistics64`, `IOHIDEventSystemClient`.
public final class SystemStats: SystemStatsProviding {
    /// A fresh sample costs a sensor sweep, so `status` callers polling faster than this share one;
    /// it also keeps the CPU window long enough to mean something (a window shorter than one tick reads as 100 % or nothing).
    public static let reuseInterval: TimeInterval = 5
    private var lastTicks: [UInt64]?
    private var cached: (at: Date, sample: SystemSample)?
    private let now: () -> Date

    public init(now: @escaping () -> Date = Date.init) { self.now = now }

    public func sample() -> SystemSample {
        let t = now()
        if let c = cached, t.timeIntervalSince(c.at) >= 0, t.timeIntervalSince(c.at) < Self.reuseInterval { return c.sample }
        let s = fresh()
        cached = (t, s)
        return s
    }

    private func fresh() -> SystemSample {
        let battery = Self.smartBattery()
        return SystemSample(
            batteryHealthPercent: battery.flatMap(SystemStatsMath.batteryHealth),
            batteryCycles: battery?["CycleCount"] as? Int,
            cpuLoadPercent: cpuLoad(),
            memoryUsedBytes: Self.memoryUsed(),
            memoryTotalBytes: ProcessInfo.processInfo.physicalMemory,
            temperatureC: SensorReader.shared?.hottestCelsius(),
            thermalState: SystemStatsMath.thermalStateName(ProcessInfo.processInfo.thermalState))
    }

    /// Load since the previous sample; the first sample measures a short 200 ms window.
    private func cpuLoad() -> Double? {
        guard let now = Self.cpuTicks() else { return nil }
        var prev = lastTicks
        if prev == nil {
            prev = now
            usleep(200_000)
            guard let again = Self.cpuTicks() else { return nil }
            lastTicks = again
            return SystemStatsMath.cpuLoad(from: now, to: again)
        }
        lastTicks = now
        return SystemStatsMath.cpuLoad(from: prev!, to: now)
    }

    static func smartBattery() -> [String: Any]? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(s, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return props?.takeRetainedValue() as? [String: Any]
    }

    static func cpuTicks() -> [UInt64]? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        return [UInt64(t.0), UInt64(t.1), UInt64(t.2), UInt64(t.3)]
    }

    /// App memory + wired + compressed, as Activity Monitor's "Memory Used".
    static func memoryUsed() -> UInt64? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return nil }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let app = UInt64(vm.internal_page_count) &- UInt64(vm.purgeable_count)
        let pages = app + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)
        return pages * UInt64(pageSize)
    }
}

/// Temperature sensors through the IOHIDEventSystemClient SPI, resolved with `dlsym` so a missing
/// symbol yields nil rather than a launch failure.
final class SensorReader: @unchecked Sendable {
    typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    typealias SetMatchingFn = @convention(c) (AnyObject, CFDictionary) -> Int32
    typealias CopyServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    typealias CopyEventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    typealias GetFloatFn = @convention(c) (AnyObject, Int32) -> Double
    typealias CopyPropertyFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?

    static let temperatureEvent: Int64 = 15
    static let shared = SensorReader()

    private let client: AnyObject
    private let copyServices: CopyServicesFn
    private let copyEvent: CopyEventFn
    private let getFloat: GetFloatFn
    private let copyProperty: CopyPropertyFn

    private init?() {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let c = dlsym(h, "IOHIDEventSystemClientCreate"),
              let m = dlsym(h, "IOHIDEventSystemClientSetMatching"),
              let s = dlsym(h, "IOHIDEventSystemClientCopyServices"),
              let e = dlsym(h, "IOHIDServiceClientCopyEvent"),
              let f = dlsym(h, "IOHIDEventGetFloatValue"),
              let p = dlsym(h, "IOHIDServiceClientCopyProperty") else { return nil }
        let create = unsafeBitCast(c, to: CreateFn.self)
        guard let cl = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        // Apple vendor page 0xff00, usage 5: temperature sensors.
        let match = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary
        _ = unsafeBitCast(m, to: SetMatchingFn.self)(cl, match)
        client = cl
        copyServices = unsafeBitCast(s, to: CopyServicesFn.self)
        copyEvent = unsafeBitCast(e, to: CopyEventFn.self)
        getFloat = unsafeBitCast(f, to: GetFloatFn.self)
        copyProperty = unsafeBitCast(p, to: CopyPropertyFn.self)
    }

    func hottestCelsius() -> Double? {
        guard let services = copyServices(client)?.takeRetainedValue() as? [AnyObject] else { return nil }
        var readings: [(name: String, celsius: Double)] = []
        for svc in services {
            guard let ev = copyEvent(svc, Self.temperatureEvent, 0, 0)?.takeRetainedValue() else { continue }
            let t = getFloat(ev, Int32(Self.temperatureEvent << 16))
            let name = copyProperty(svc, "Product" as CFString)?.takeRetainedValue() as? String ?? ""
            readings.append((name, t))
        }
        return SystemStatsMath.hottest(readings).map { ($0 * 10).rounded() / 10 }
    }
}
