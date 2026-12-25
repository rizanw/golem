// golem-agent: the user-session part, started at login and kept alive by launchd.
import Foundation
import GolemCore
import GolemSystem

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)

// Puts the agent in System Settings › Input Monitoring so the owner can grant it.
HIDSeizer.requestAccess()

let agent = Agent(drivers: [
    .display: DisplayProtection(touchBar: SystemTouchBar()),
    .input: InputProtection(),
    .mic: MicProtection(),
], access: HIDSeizer.accessGranted)
agent.start(wake: SystemPowerEvents(), lid: ClamshellPoller())
dispatchMain()
