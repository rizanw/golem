import Foundation
import HeadlessCore
import HeadlessSystem

/// Battery guard in the daemon: decides with the pure `guardDecision`,
/// records the episode, and carries out the sleep sequence.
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
            // Each evaluation in an episode that still finds low battery (re)issues the sequence,
            // so a sleep macOS refused is retried on the next tick.
            sleepSequence()

        case .stayAwake:
            switch ps {
            case .mains, .noBattery:
                if state.guardEpisodeActive { endEpisode() }
                keepAwake()
                // Turn the brief wake on charger attach into a full one.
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
            log("could not save Battery_Guard record: \(error); sleeping anyway")
        }
        state = next
    }

    private func endEpisode() {
        var next = state
        next.guardEpisodeActive = false
        do { try store.save(next) } catch { log("could not save end of Battery_Guard episode: \(error)") }
        state = next
        power.cancelScheduledWake()
    }

    /// Clear `SleepDisabled` → release assertion → schedule the fallback wake → `pmset sleepnow`.
    /// Failures are logged and retried next tick.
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
            log("Battery_Guard sleep refused: \(error); retrying on the next tick")
        }
    }

    private func keepAwake() {
        do { try ensureAwake() } catch { log("could not keep the Mac awake: \(error)") }
    }
}
