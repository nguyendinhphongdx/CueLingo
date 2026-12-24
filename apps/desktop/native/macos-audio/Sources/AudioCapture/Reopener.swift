import Foundation

/// Decides when a capture is reopened after its device changed. Everything runs on the queue `schedule` uses.
///
/// Opening a Bluetooth microphone changes the headset's profile, which is itself a device change, so reopening is
/// slowed down when it keeps happening. A device that will not open is reported once and then still tried, because it
/// may come back without another event.
final class Reopener {
    static let settled = 5.0
    static let retry = 0.5
    static let slowest = 8.0
    static let attemptsBeforeReport = 6

    private let now: () -> Double
    private let schedule: (Double, @escaping () -> Void) -> Void
    /// Reopens when needed; false when the capture is off or already on the right device.
    private let reopen: () throws -> Bool
    var onFailure: ((Error) -> Void)?
    var onRecovery: (() -> Void)?

    /// When the next attempt is due, and which scheduled call is that attempt; an event can bring it forward.
    private var due: Double?
    private var scheduled = 0
    private var lastOpened = -Double.infinity
    private var inARow = 0
    private var failures = 0

    init(
        now: @escaping () -> Double, schedule: @escaping (Double, @escaping () -> Void) -> Void,
        reopen: @escaping () throws -> Bool
    ) {
        self.now = now
        self.schedule = schedule
        self.reopen = reopen
    }

    convenience init(queue: DispatchQueue, reopen: @escaping () throws -> Bool) {
        self.init(
            now: { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 },
            schedule: { delay, work in queue.asyncAfter(deadline: .now() + delay, execute: work) }, reopen: reopen)
    }

    /// The device changed, or may have.
    func changed() {
        if failures > 0 {
            // Perhaps the device it was waiting for. Not at once: a failed opening can itself cause an event.
            if now() + Self.retry < due ?? .infinity { attempt(after: Self.retry) }
            return
        }
        guard due == nil else { return }
        if now() - lastOpened >= Self.settled { inARow = 0 }
        attempt(after: inARow == 0 ? 0 : min(Self.retry * pow(2, Double(inARow - 1)), Self.slowest))
    }

    /// The capture was switched on or off by its owner: earlier failures and attempts no longer count.
    func reset() {
        failures = 0
        due = nil
        scheduled += 1
    }

    private func attempt(after delay: Double) {
        due = now() + delay
        scheduled += 1
        let id = scheduled
        schedule(delay) { [weak self] in
            guard let self, id == self.scheduled else { return }
            self.attempt()
        }
    }

    private func attempt() {
        due = nil
        do {
            guard try reopen() else { return }
            lastOpened = now()
            inARow += 1
            let reported = failures >= Self.attemptsBeforeReport
            failures = 0
            if reported { onRecovery?() }
        } catch {
            failures += 1
            if failures == Self.attemptsBeforeReport { onFailure?(error) }
            attempt(after: failures < Self.attemptsBeforeReport ? Self.retry : Self.slowest)
        }
    }
}
