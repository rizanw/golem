// headlessd: the root daemon, started and kept alive by launchd.
import Foundation
import HeadlessCore
import HeadlessSystem

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)

// The main queue is serviced by the main run loop, which also delivers IOPS power-source notifications.
let daemon = Daemon(
    store: StateStore(),
    power: PowerControl(),
    source: PowerSource(),
    wake: SystemPowerEvents(),
    queue: .main,
    // Always false, so turning off with the lid closed is always confirmed.
    externalDisplay: { false },
    stats: SystemStats(),
    tailscale: Tailscale(ownerUID: StateStore().ownerUID(), webPort: WebServer.port),
    filter: PacketFilter()
)
do {
    try daemon.start()
} catch {
    FileHandle.standardError.write(Data("headlessd: cannot start: \(error)\n".utf8))
    // A non-zero exit lets launchd's KeepAlive restart us.
    exit(1)
}
nonisolated(unsafe) var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    s.setEventHandler { daemon.stop(); exit(0) }
    s.resume()
    signalSources.append(s)
}
CFRunLoopRun()
