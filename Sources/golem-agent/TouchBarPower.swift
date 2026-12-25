import Foundation
import notify

/// The Touch Bar's screen, behind a protocol so `DisplayProtection` is testable.
protocol TouchBarPower: AnyObject {
    /// nil when the Mac has no Touch Bar.
    func isOn() -> Bool?
    /// Returns once the Touch Bar has changed; false when it did not.
    func setOn(_ on: Bool) -> Bool
}

/// Switches with `DFRBrightnessClient` (private framework, loaded at run time) and reads the state TouchBarServer
/// publishes. The switch stays as set after this process ends.
final class SystemTouchBar: TouchBarPower {
    /// Bits of `com.apple.system.touchbarserver.state`: 0x1 while lit, 0x5 while off, 0 without a Touch Bar.
    private static let present: UInt64 = 0x1
    private static let off: UInt64 = 0x4

    private let token: Int32?
    private lazy var client: NSObject? = {
        dlopen("/System/Library/PrivateFrameworks/DFRBrightness.framework/DFRBrightness", RTLD_LAZY)
        return (NSClassFromString("DFRBrightnessClient") as? NSObject.Type)?.init()
    }()

    init() {
        var t: Int32 = 0
        token = notify_register_check("com.apple.system.touchbarserver.state", &t) == UInt32(NOTIFY_STATUS_OK) ? t : nil
    }

    deinit {
        if let token { notify_cancel(token) }
    }

    func isOn() -> Bool? {
        guard let token else { return nil }
        var state: UInt64 = 0
        guard notify_get_state(token, &state) == UInt32(NOTIFY_STATUS_OK), state & Self.present != 0 else { return nil }
        return state & Self.off == 0
    }

    func setOn(_ on: Bool) -> Bool {
        guard let now = isOn() else { return false }
        if now == on { return true }
        let selector = NSSelectorFromString(on ? "turnOn" : "turnOff")
        guard let client, client.responds(to: selector) else { return false }
        typealias Call = @convention(c) (AnyObject, Selector) -> Bool
        _ = unsafeBitCast(client.method(for: selector), to: Call.self)(client, selector)
        for _ in 0..<25 {
            if isOn() == on { return true }
            usleep(20_000)
        }
        return false
    }
}
