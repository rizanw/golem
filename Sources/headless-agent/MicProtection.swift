import CoreAudio
import Foundation
import HeadlessCore

/// What the built-in input device offers and its current values.
struct MicReading: Equatable {
    var muteSettable: Bool
    var volumeSettable: Bool
    var muted: Bool
    var volume: Float
}

/// The built-in CoreAudio input device, behind a protocol so `MicProtection` is testable.
protocol MicControl: AnyObject {
    /// nil when the Mac has no built-in input device.
    func read() -> MicReading?
    func setMuted(_ on: Bool) -> Bool
    func setVolume(_ v: Float) -> Bool
    /// Calls `handler` (on any thread) when the mute, the input volume or the device list changes.
    func observe(_ handler: @escaping @Sendable () -> Void)
}

/// Keeps the built-in microphone muted: input mute where it is settable, otherwise input
/// volume zero. Only the property it changed is put back. Nothing is recorded, so no microphone permission is needed.
final class MicProtection: ProtectionDriver, @unchecked Sendable {
    enum MicError: Error, Equatable, CustomStringConvertible {
        case cannotMute, setFailed
        var description: String {
            switch self {
            case .cannotMute: "built-in microphone has no settable mute or input volume"
            case .setFailed: "could not mute the built-in microphone"
            }
        }
    }

    let mic: MicControl
    private let lock = NSLock()
    private var original: MicReading?
    private var engaged = false
    private var handler: (@Sendable () -> Void)?

    init(mic: MicControl = CoreAudioMic()) {
        self.mic = mic
        mic.observe { [weak self] in self?.changed() }
    }

    func observeChanges(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { self.handler = handler }
    }

    func capture() -> Snapshot? {
        lock.withLock {
            if original == nil { original = mic.read() }
            return original.map { .mic(muted: $0.muted, volume: $0.volume) }
        }
    }

    func engage() throws {
        try lock.withLock {
            engaged = true
            guard let r = mic.read() else { throw NothingToEngage.noBuiltInDevice }
            if original == nil { original = r }
            if r.muteSettable {
                if !r.muted, !mic.setMuted(true) { throw MicError.setFailed }
            } else if r.volumeSettable {
                if r.volume > 0, !mic.setVolume(0) { throw MicError.setFailed }
            } else {
                throw MicError.cannotMute
            }
        }
    }

    func restore(_ s: Snapshot?) {
        lock.withLock {
            engaged = false
            var muted = original?.muted
            var volume = original?.volume
            if case .mic(let m, let v)? = s { muted = m; volume = v }
            original = nil
            guard let r = mic.read() else { return }
            if r.muteSettable {
                if let muted { _ = mic.setMuted(muted) }
            } else if r.volumeSettable, let volume {
                _ = mic.setVolume(volume)
            }
        }
    }

    /// Something changed the device; report it if the microphone is no longer silent.
    func changed() {
        let notify: (@Sendable () -> Void)? = lock.withLock {
            guard engaged, let r = mic.read() else { return nil }
            let silent = r.muteSettable ? r.muted : (r.volumeSettable ? r.volume == 0 : true)
            return silent ? nil : handler
        }
        notify?()
    }
}

/// CoreAudio: the input device whose transport type is built-in; mute and volume on the main element,
/// input scope. Listeners follow the device if the device list changes.
final class CoreAudioMic: MicControl, @unchecked Sendable {
    private let queue = DispatchQueue(label: "headless-agent.mic")
    private var listening: AudioDeviceID?
    private var handler: (@Sendable () -> Void)?
    private lazy var deviceListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.follow()
        self?.handler?()
    }
    private lazy var valueListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.handler?() }

    init() {}

    private static func address(_ s: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeInput) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static let devicesAddress = address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
    private static let muteAddress = address(kAudioDevicePropertyMute)
    private static let volumeAddress = address(kAudioDevicePropertyVolumeScalar)

    func builtInInput() -> AudioDeviceID? {
        if case .found(let id) = scanBuiltInInput() { return id }
        return nil
    }

    /// Present with a built-in input device, absent when every read succeeded and none is built in,
    /// unknown when any CoreAudio read fails.
    func builtInInputPresence() -> Presence {
        switch scanBuiltInInput() {
        case .found: .present
        case .none: .absent
        case .readFailed: .unknown
        }
    }

    private enum Scan { case found(AudioDeviceID), none, readFailed }

    /// The first input device whose transport type is built-in and that has input streams.
    private func scanBuiltInInput() -> Scan {
        var a = Self.devicesAddress
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr else { return .readFailed }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return .readFailed }
        var failed = false
        for id in ids {
            var t: UInt32 = 0
            var tSize = UInt32(MemoryLayout<UInt32>.size)
            var ta = Self.address(kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal)
            guard AudioObjectGetPropertyData(id, &ta, 0, nil, &tSize, &t) == noErr else { failed = true; continue }
            guard t == kAudioDeviceTransportTypeBuiltIn else { continue }
            var sa = Self.address(kAudioDevicePropertyStreams)
            var sSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &sa, 0, nil, &sSize) == noErr else { failed = true; continue }
            if sSize > 0 { return .found(id) }
        }
        return failed ? .readFailed : .none
    }

    private func settable(_ id: AudioDeviceID, _ address: AudioObjectPropertyAddress) -> Bool {
        var a = address
        var s: DarwinBoolean = false
        return AudioObjectHasProperty(id, &a) && AudioObjectIsPropertySettable(id, &a, &s) == noErr && s.boolValue
    }

    private func get<T: BitwiseCopyable>(_ id: AudioDeviceID, _ address: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var a = address
        var v = initial
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(id, &a), AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr else { return nil }
        return v
    }

    private func set<T: BitwiseCopyable>(_ id: AudioDeviceID, _ address: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var a = address
        var v = value
        return AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v) == noErr
    }

    func read() -> MicReading? {
        guard let id = builtInInput() else { return nil }
        return MicReading(muteSettable: settable(id, Self.muteAddress),
                          volumeSettable: settable(id, Self.volumeAddress),
                          muted: (get(id, Self.muteAddress, UInt32(0)) ?? 0) != 0,
                          volume: get(id, Self.volumeAddress, Float32(0)) ?? 0)
    }

    func setMuted(_ on: Bool) -> Bool {
        guard let id = builtInInput() else { return false }
        return set(id, Self.muteAddress, UInt32(on ? 1 : 0))
    }

    func setVolume(_ v: Float) -> Bool {
        guard let id = builtInInput() else { return false }
        return set(id, Self.volumeAddress, Float32(v))
    }

    func observe(_ handler: @escaping @Sendable () -> Void) {
        queue.sync {
            guard self.handler == nil else { return }
            self.handler = handler
            var a = Self.devicesAddress
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue, deviceListener)
        }
        queue.async { self.follow() }
    }

    /// On `queue`: moves the mute and volume listeners to the current built-in input device.
    private func follow() {
        let id = builtInInput()
        guard id != listening else { return }
        if let old = listening {
            for var a in [Self.muteAddress, Self.volumeAddress] {
                AudioObjectRemovePropertyListenerBlock(old, &a, queue, valueListener)
            }
        }
        listening = id
        if let id {
            for var a in [Self.muteAddress, Self.volumeAddress] where AudioObjectHasProperty(id, &a) {
                AudioObjectAddPropertyListenerBlock(id, &a, queue, valueListener)
            }
        }
    }
}
