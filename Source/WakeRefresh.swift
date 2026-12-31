import Foundation

// All delayed work requests a new, read-only route inspection. It never holds a
// destination or an action to replay against a later network.
@MainActor final class WakeRefresh {
    typealias Delay = @MainActor (Int) async throws -> Void
    private let health: HealthMonitor
    private let delay: Delay
    private let refresh: () -> Void
    private var task: Task<Void, Never>?
    private(set) var generation = 0
    private(set) var sleeping = false
    private(set) var settling = false
    private(set) var online = true
    var canCheck: Bool { !sleeping && !settling }
    var canProbe: Bool { canCheck && online }
    var stabilizing: Bool { task != nil }

    init(health: HealthMonitor, delay: @escaping Delay = { try await Task.sleep(for: .seconds($0)) },
         refresh: @escaping () -> Void) {
        self.health = health
        self.delay = delay
        self.refresh = refresh
        health.requestInspection = refresh
    }

    func sleep() {
        generation += 1
        sleeping = true
        task?.cancel()
        task = nil
        settling = false
        health.invalidate()
    }

    func wake(online: Bool) {
        sleeping = false
        networkChanged(online: online)
    }

    func networkChanged(online: Bool) {
        guard !sleeping else { return }
        self.online = online
        generation += 1
        let ticket = generation
        task?.cancel()
        health.invalidate()
        settling = true
        // DHCP, DNS and the VPN can return at different times. Resample even if
        // NWPath stays satisfied throughout. A later path change starts a new cycle.
        task = Task { [weak self, delay] in
            for seconds in [2, 5, 15] {
                do { try await delay(seconds) } catch { return }
                guard !Task.isCancelled, let self, self.generation == ticket else { return }
                self.settling = false
                self.refresh()
            }
            self?.task = nil
        }
    }

    func accepts(_ ticket: Int) -> Bool { canCheck && generation == ticket }

    func keepLedger(previous: Set<Route>, report: Report) -> Bool {
        guard !previous.isSubset(of: report.existing) else { return false }
        return !canProbe || stabilizing || !report.summary.ready || report.gateways.isEmpty
    }
}
