import CoreGraphics
import Foundation
import GolemCore
import GolemSystem

/// The built-in panel's backlight, behind a protocol so `DisplayProtection` is testable.
protocol Backlight: AnyObject {
    /// The built-in display's brightness (0...1), or nil when it cannot be read: lid closed or no built-in display.
    func brightness() -> Float?
    /// False when the built-in display cannot be reached or refuses the value.
    func setBrightness(_ v: Float) -> Bool
    func lidState() -> LidState
}

/// `DisplayServices` (private framework, loaded at run time) on the built-in display found by `CGDisplayIsBuiltin`.
/// With the lid closed the built-in display is offline, so `brightness()` is nil.
final class DisplayServicesBacklight: Backlight {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private let get: GetFn?
    private let set: SetFn?
    private let power = PowerControl()

    init() {
        let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        get = h.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: GetFn.self) }
        set = h.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: SetFn.self) }
    }

    private func builtInID() -> CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &n) == .success else { return nil }
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    func brightness() -> Float? {
        guard let get, let id = builtInID() else { return nil }
        var b: Float = 0
        return get(id, &b) == 0 ? b : nil
    }

    func setBrightness(_ v: Float) -> Bool {
        guard let set, let id = builtInID() else { return false }
        return set(id, v) == 0
    }

    func lidState() -> LidState { power.lidState() }
}

/// Keeps the built-in display dark: brightness zero switches a MacBook's backlight off. A Touch Bar is switched off with it.
/// External displays are never touched. A 1-second poll reports any brightness change or the panel coming
/// back (lid opened) so the agent engages again, and finishes a restore that the closed lid held back.
final class DisplayProtection: ProtectionDriver, @unchecked Sendable {
    struct SetFailed: Error, CustomStringConvertible {
        var description: String { "could not set the built-in display's brightness" }
    }
    static let dark: Float = 0.001

    let backlight: Backlight
    let touchBar: TouchBarPower?
    /// The Touch Bar did not switch off. The poll then ignores it, or it would engage again every second.
    private var touchBarRefused = false
    private let lock = NSLock()
    /// Brightness from before engaging, as first seen; nil until the panel could be read.
    private var original: Float?
    private var engaged = false
    /// A restore the closed lid held back; written once the panel can be reached.
    private var pendingRestore: Float?
    private var handler: (@Sendable () -> Void)?
    private var timer: DispatchSourceTimer?

    init(backlight: Backlight = DisplayServicesBacklight(), touchBar: TouchBarPower? = nil, pollInterval: TimeInterval? = 1) {
        self.backlight = backlight
        self.touchBar = touchBar
        if let pollInterval {
            let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "golem-agent.display"))
            t.schedule(deadline: .now() + pollInterval, repeating: pollInterval, leeway: .milliseconds(200))
            t.setEventHandler { [weak self] in self?.poll() }
            t.resume()
            timer = t
        }
    }

    deinit { timer?.cancel() }

    func observeChanges(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { self.handler = handler }
    }

    func capture() -> Snapshot? {
        lock.withLock {
            if original == nil { original = backlight.brightness() }
            return original.map { .display(brightness: $0) }
        }
    }

    func engage() throws {
        try lock.withLock {
            engaged = true
            pendingRestore = nil
            guard let b = backlight.brightness() else {
                // Lid closed: the panel is off and offline. The poll reports it when the lid opens.
                if backlight.lidState() == .closed { throw NothingToEngage("lid closed, built-in display off") }
                throw NothingToEngage.noBuiltInDevice
            }
            if original == nil { original = b }
            if b > Self.dark, !backlight.setBrightness(0) { throw SetFailed() }
            if let touchBar, touchBar.isOn() == true, !touchBar.setOn(false) {
                touchBarRefused = true
                throw NothingToEngage("Touch Bar could not be turned off")
            }
            touchBarRefused = false
        }
    }

    func restore(_ s: Snapshot?) {
        lock.withLock {
            engaged = false
            touchBarRefused = false
            lightTouchBar()
            var value = original
            if case .display(let b)? = s { value = b }
            original = nil
            guard let value else { return }
            pendingRestore = backlight.setBrightness(value) ? nil : value
        }
    }

    var restorePending: Bool { lock.withLock { pendingRestore != nil } }

    private func lightTouchBar() {
        if touchBar?.isOn() == false { _ = touchBar?.setOn(true) }
    }

    /// One poll tick; internal for tests.
    func poll() {
        let notify: (@Sendable () -> Void)? = lock.withLock {
            if let v = pendingRestore, backlight.brightness() != nil {
                if backlight.setBrightness(v) { pendingRestore = nil }
                lightTouchBar()
                return nil
            }
            guard engaged, let b = backlight.brightness() else { return nil }
            return b > Self.dark || (!touchBarRefused && touchBar?.isOn() == true) ? handler : nil
        }
        notify?()
    }
}
