import XCTest

@testable import AudioCapture

final class ReopenerTests: XCTestCase {
    private struct Broken: Error {}
    private var time = 0.0
    private var queue: [(at: Double, work: () -> Void)] = []

    private func reopener(_ reopen: @escaping () throws -> Bool) -> Reopener {
        Reopener(now: { self.time }, schedule: { self.queue.append((self.time + $0, $1)) }, reopen: reopen)
    }

    private func run(until end: Double) {
        while let next = queue.indices.min(by: { queue[$0].at < queue[$1].at }), queue[next].at <= end {
            let item = queue.remove(at: next)
            time = max(time, item.at)
            item.work()
        }
        time = end
    }

    func testAChangeReopensAtOnceAndRepeatedEventsCountOnce() {
        var opened = 0
        let subject = reopener { opened += 1; return true }
        subject.changed()
        subject.changed()
        run(until: 0)
        XCTAssertEqual(opened, 1)
    }

    func testReopeningThatCausesTheNextChangeSlowsDown() {
        var opened = 0
        var subject: Reopener!
        subject = reopener { opened += 1; self.queue.append((self.time, { subject.changed() })); return true }
        subject.changed()
        run(until: 60)
        XCTAssertLessThan(opened, 15)
    }

    func testADeadDeviceIsReportedOnceAndItsReturnToo() {
        var works = false, failures = 0, recoveries = 0
        let subject = reopener { if works { return true }; throw Broken() }
        subject.onFailure = { _ in failures += 1 }
        subject.onRecovery = { recoveries += 1 }
        subject.changed()
        run(until: 30)
        XCTAssertEqual([failures, recoveries], [1, 0])
        works = true
        run(until: 60)
        XCTAssertEqual([failures, recoveries], [1, 1])
        XCTAssertTrue(queue.isEmpty)
    }

    func testADeviceThatAppearsDuringTheLongWaitIsOpenedSoon() {
        var works = false, opened = 0
        let subject = reopener { if works { opened += 1; return true }; throw Broken() }
        subject.changed()
        run(until: 5)
        works = true
        subject.changed()
        subject.changed()
        run(until: 5.6)
        XCTAssertEqual(opened, 1)
        run(until: 30)
        XCTAssertEqual(opened, 1)
    }

    func testAnOldAttemptDoesNotDelayEventsAfterTheCaptureWasSwitchedOnAgain() {
        var works = false, opened = 0
        let subject = reopener { if works { opened += 1; return true }; throw Broken() }
        subject.changed()
        run(until: 5)
        works = true
        subject.reset()
        subject.changed()
        run(until: 5)
        XCTAssertEqual(opened, 1)
        run(until: 30)
        XCTAssertEqual(opened, 1)
    }

    func testNothingIsTriedAgainOnceTheCaptureIsOff() {
        let subject = reopener { false }
        subject.changed()
        run(until: 10)
        XCTAssertTrue(queue.isEmpty)
    }
}
