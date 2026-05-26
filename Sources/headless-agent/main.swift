// headless-agent: the user-session part, started at login and kept alive by launchd.
import Foundation
import HeadlessCore
import HeadlessSystem

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)

// Puts the agent in System Settings › Input Monitoring so the Owner can grant it.
HIDSeizer.requestAccess()

let agent = Agent(drivers: [
    .display: DisplayProtection(),
    .input: InputProtection(),
    .mic: MicProtection(),
])
agent.start(wake: SystemPowerEvents(), lid: ClamshellPoller())
dispatchMain()
