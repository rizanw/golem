import Foundation
import GolemCore
import GolemSystem

/// The daemon side of the battery guard: `guardDecision` decides, this records the episode
/// and carries out the sleep sequence.
extension Controller {
    /// The fixed fallback-wake interval, chosen to keep battery use low during an outage.
    static let fallbackWakeInterval: TimeInterval = 30 * 60

    /// Called on every power-source notification, wake and 30-second tick.
    func evaluateGuard(didWake: Bool = false) {
        // Inactive while headless mode is off.
        guard state.headlessMode else { return }
        let ps = source.current()

        switch guardDecision(mode: state.headlessMode, power: ps, threshold: state.lowBatteryThreshold) {
        case .sleep:
            guard case .battery(let pct) = ps else { return }
            if !state.guardEpisodeActive { startEpisode(batteryPercent: pct) }
            // Every evaluation that still finds low battery issues the sequence again, so a sleep
            // macOS refused is retried on the next tick.
            sleepSequence()

        case .stayAwake:
            switch ps {
            case .mains, .noBattery:
                if state.guardEpisodeActive { endEpisode() }
                keepAwake()
                // Plugging in the charger wakes the Mac only briefly; turn that into a full wake.
                if didWake { power.declareUserActivity() }
            case .battery:
                // Above the threshold: keep awake, unless an episode is still open (it ends only on mains).
                if !state.guardEpisodeActive { keepAwake() }
            }
        }
    }

    /// One record per episode, persisted before the sleep is issued.
    private func startEpisode(batteryPercent: Int) {
        var next = state
        next.guardEpisodeActive = true
        next.guardRecord = GuardRecord(at: now(), batteryPercent: batteryPercent)
        do {
            try store.save(next)
        } catch {
            log("could not save battery guard record: \(error); sleeping anyway")
        }
        state = next
    }

    private func endEpisode() {
        var next = state
        next.guardEpisodeActive = false
        do { try store.save(next) } catch { log("could not save end of battery guard episode: \(error)") }
        state = next
        power.cancelScheduledWake()
    }

    /// Clears `SleepDisabled`, releases the assertion, schedules the fallback wake, then runs
    /// `pmset sleepnow`. A failed step is logged and the whole sequence is retried on the next tick.
    private func sleepSequence() {
        do {
            if power.sleepDisabled() { try power.setSleepDisabled(false) }
            power.holdIdleAssertion(false)
            do {
                try power.scheduleWake(at: now().addingTimeInterval(Self.fallbackWakeInterval))
            } catch {
                log("could not schedule the fallback wake: \(error); sleeping anyway")
            }
            try power.sleepNow()
        } catch {
            log("battery guard sleep refused: \(error); retrying on the next tick")
        }
    }

    private func keepAwake() {
        do { try ensureAwake() } catch { log("could not keep the Mac awake: \(error)") }
    }
}
