import Foundation
import IOKit
import IOKit.pwr_mgt

/// System wake notifications for the daemon.
public protocol WakeNotifying: AnyObject {
    /// Calls `handler` on `queue` each time the Mac has powered on after sleep.
    func observeWake(on queue: DispatchQueue, _ handler: @escaping () -> Void)
}

/// `IORegisterForSystemPower`. Sleep requests are always allowed promptly so the battery guard's
/// `pmset sleepnow` is never delayed by this registration.
public final class SystemPowerEvents: WakeNotifying, @unchecked Sendable {
    private var rootPort: io_connect_t = 0
    private var notifier: io_object_t = 0
    private var port: IONotificationPortRef?
    private var handler: (() -> Void)?

    public init() {}

    public func observeWake(on queue: DispatchQueue, _ handler: @escaping () -> Void) {
        guard self.handler == nil else { return }
        self.handler = handler
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        rootPort = IORegisterForSystemPower(ctx, &port, { ctx, _, type, arg in
            guard let ctx else { return }
            let me = Unmanaged<SystemPowerEvents>.fromOpaque(ctx).takeUnretainedValue()
            me.message(type, arg)
        }, &notifier)
        if rootPort != 0, let port { IONotificationPortSetDispatchQueue(port, queue) }
    }

    // iokit_common_msg(0x270 / 0x280 / 0x300); the C macros are not imported into Swift.
    static let canSystemSleep: natural_t = 0xE000_0270
    static let systemWillSleep: natural_t = 0xE000_0280
    static let systemHasPoweredOn: natural_t = 0xE000_0300

    private func message(_ type: natural_t, _ arg: UnsafeMutableRawPointer?) {
        switch type {
        case Self.canSystemSleep, Self.systemWillSleep:
            IOAllowPowerChange(rootPort, Int(bitPattern: arg))
        case Self.systemHasPoweredOn:
            handler?()
        default:
            break
        }
    }

    deinit {
        if notifier != 0 { IODeregisterForSystemPower(&notifier) }
        if rootPort != 0 { IOServiceClose(rootPort) }
        if let port { IONotificationPortDestroy(port) }
    }
}
