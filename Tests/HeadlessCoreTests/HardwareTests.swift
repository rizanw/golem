import Testing
@testable import HeadlessCore

private func randomPresence(_ g: inout SeededRandom) -> Presence {
    [Presence.present, .absent, .unknown].randomElement(using: &g)!
}

private func randomOptionalBool(_ g: inout SeededRandom) -> Bool? {
    [nil, false, true].randomElement(using: &g)!
}

@Suite("A failed read is never absent")
struct HardwarePropertyTests {
    @Test(arguments: propertySeeds)
    func failedReadIsNeverAbsent(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let hasBattery = randomOptionalBool(&g)
            let rootFound = Bool.random(using: &g)
            let clamshell = randomOptionalBool(&g)
            let agent: AgentHardware? = Bool.random(using: &g)
                ? nil
                : AgentHardware(builtInDisplay: randomPresence(&g), builtInInput: randomPresence(&g),
                                builtInMic: randomPresence(&g))

            let battery = batteryPresence(hasInternalBattery: hasBattery)
            let lid = lidPresence(rootDomainFound: rootFound, clamshellState: clamshell)
            let p = hardwareProfile(battery: battery, lid: lid, agent: agent)

            // Absent only when the read succeeded and found no device.
            #expect((p.battery == .absent) == (hasBattery == false))
            #expect((p.battery == .unknown) == (hasBattery == nil))
            #expect((p.lid == .absent) == (rootFound && clamshell == nil))
            #expect((p.lid == .unknown) == !rootFound)

            // Agent items: copied from the agent, unknown without one; display forced present by a lid.
            #expect(p.builtInInput == (agent?.builtInInput ?? .unknown))
            #expect(p.builtInMic == (agent?.builtInMic ?? .unknown))
            if p.lid == .present {
                #expect(p.builtInDisplay == .present)
            } else {
                #expect(p.builtInDisplay == (agent?.builtInDisplay ?? .unknown))
            }
            if agent == nil {
                #expect(p.builtInInput != .absent && p.builtInMic != .absent && p.builtInDisplay != .absent)
            }
        }
    }
}

@Suite("Hardware_Profile classification")
struct HardwareTests {
    @Test func battery() {
        #expect(batteryPresence(hasInternalBattery: nil) == .unknown)
        #expect(batteryPresence(hasInternalBattery: false) == .absent)
        #expect(batteryPresence(hasInternalBattery: true) == .present)
    }

    @Test func lid() {
        #expect(lidPresence(rootDomainFound: false, clamshellState: nil) == .unknown)
        #expect(lidPresence(rootDomainFound: false, clamshellState: true) == .unknown)
        #expect(lidPresence(rootDomainFound: true, clamshellState: nil) == .absent)
        #expect(lidPresence(rootDomainFound: true, clamshellState: false) == .present)
        #expect(lidPresence(rootDomainFound: true, clamshellState: true) == .present)
    }

    @Test func unknownProfile() {
        let u = HardwareProfile.unknown
        #expect([u.battery, u.lid, u.builtInDisplay, u.builtInInput, u.builtInMic].allSatisfy { $0 == .unknown })
    }

    @Test func laptopWithLidClosedBeforeAgent() {
        let p = hardwareProfile(battery: .present, lid: .present, agent: nil)
        #expect(p == HardwareProfile(battery: .present, lid: .present, builtInDisplay: .present,
                                     builtInInput: .unknown, builtInMic: .unknown))
    }

    @Test func laptopLidOverridesAgentDisplay() {
        let agent = AgentHardware(builtInDisplay: .absent, builtInInput: .present, builtInMic: .present)
        let p = hardwareProfile(battery: .present, lid: .present, agent: agent)
        #expect(p.builtInDisplay == .present)
        #expect(p.builtInInput == .present)
        #expect(p.builtInMic == .present)
    }

    @Test func desktopMac() {
        let agent = AgentHardware(builtInDisplay: .absent, builtInInput: .absent, builtInMic: .absent)
        let p = hardwareProfile(battery: .absent, lid: .absent, agent: agent)
        #expect(p == HardwareProfile(battery: .absent, lid: .absent, builtInDisplay: .absent,
                                     builtInInput: .absent, builtInMic: .absent))
    }

    @Test func desktopBeforeAgent() {
        let p = hardwareProfile(battery: .absent, lid: .absent, agent: nil)
        #expect(p.builtInDisplay == .unknown)
        #expect(p.builtInInput == .unknown)
        #expect(p.builtInMic == .unknown)
    }

    @Test func iMacWithBuiltInDisplay() {
        let agent = AgentHardware(builtInDisplay: .present, builtInInput: .absent, builtInMic: .present)
        let p = hardwareProfile(battery: .absent, lid: .absent, agent: agent)
        #expect(p.builtInDisplay == .present)
        #expect(p.builtInInput == .absent)
        #expect(p.builtInMic == .present)
    }
}

private func randomCommand(_ g: inout SeededRandom) -> Command {
    switch Int.random(in: 0..<4, using: &g) {
    case 0: .setMode(Bool.random(using: &g))
    case 1: .setProtection(Protection.allCases.randomElement(using: &g)!, Bool.random(using: &g))
    case 2: .setThreshold(Int.random(in: -10...120, using: &g))
    default: .setRemoteAccess(Bool.random(using: &g))
    }
}

@Suite("Refusal only for absent hardware")
struct HardwareRefusalPropertyTests {
    @Test(arguments: propertySeeds)
    func refusalOnlyForAbsentHardware(seed: UInt64) {
        var g = SeededRandom(seed: seed)
        for _ in 0..<propertyIterations {
            let hw = HardwareProfile(battery: randomPresence(&g), lid: randomPresence(&g),
                                     builtInDisplay: randomPresence(&g), builtInInput: randomPresence(&g),
                                     builtInMic: randomPresence(&g))
            let c = randomCommand(&g)
            let expected: CommandError? = switch c {
            case .setProtection(.display, true) where hw.builtInDisplay == .absent: .noBuiltInDisplay
            case .setProtection(.input, true) where hw.builtInInput == .absent: .noBuiltInInput
            case .setProtection(.mic, true) where hw.builtInMic == .absent: .noBuiltInMic
            case .setThreshold where hw.battery == .absent: .noBattery
            default: nil
            }
            #expect(hardwareRefusal(c, hw) == expected)
            if let e = hardwareRefusal(c, hw) { #expect(e.hardwareMessage != nil) }
        }
    }
}

@Suite("Hardware refusal")
struct HardwareRefusalTests {
    let desktop = HardwareProfile(battery: .absent, lid: .absent, builtInDisplay: .absent,
                                  builtInInput: .absent, builtInMic: .absent)

    @Test func desktopRefusesOnAndThreshold() {
        #expect(hardwareRefusal(.setProtection(.display, true), desktop) == .noBuiltInDisplay)
        #expect(hardwareRefusal(.setProtection(.input, true), desktop) == .noBuiltInInput)
        #expect(hardwareRefusal(.setProtection(.mic, true), desktop) == .noBuiltInMic)
        #expect(hardwareRefusal(.setThreshold(20), desktop) == .noBattery)
    }

    @Test func offAlwaysPasses() {
        for p in Protection.allCases {
            #expect(hardwareRefusal(.setProtection(p, false), desktop) == nil)
        }
        #expect(hardwareRefusal(.setMode(true), desktop) == nil)
        #expect(hardwareRefusal(.setRemoteAccess(true), desktop) == nil)
    }

    @Test func unknownAndPresentPass() {
        for hw in [HardwareProfile.unknown,
                   HardwareProfile(battery: .present, lid: .present, builtInDisplay: .present,
                                   builtInInput: .present, builtInMic: .present)] {
            for p in Protection.allCases { #expect(hardwareRefusal(.setProtection(p, true), hw) == nil) }
            #expect(hardwareRefusal(.setThreshold(20), hw) == nil)
        }
    }

    @Test func messages() {
        #expect(CommandError.noBattery.hardwareMessage == "this Mac has no battery")
        #expect(CommandError.noBuiltInDisplay.hardwareMessage == "this Mac has no built-in display")
        #expect(CommandError.noBuiltInInput.hardwareMessage == "this Mac has no built-in keyboard or trackpad")
        #expect(CommandError.noBuiltInMic.hardwareMessage == "this Mac has no built-in microphone")
        #expect(CommandError.thresholdOutOfRange.hardwareMessage == nil)
        #expect(CommandError.heartbeatOff.hardwareMessage == nil)
        #expect(CommandError.noBattery.heartbeatReason == nil)
        #expect(CommandError.noBattery.rawValue == "no_battery")
        #expect(CommandError.noBuiltInDisplay.rawValue == "no_built_in_display")
        #expect(CommandError.noBuiltInInput.rawValue == "no_built_in_input")
        #expect(CommandError.noBuiltInMic.rawValue == "no_built_in_mic")
    }
}
