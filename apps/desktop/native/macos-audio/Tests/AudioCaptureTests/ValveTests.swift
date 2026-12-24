import XCTest

@testable import AudioCapture

final class ValveTests: XCTestCase {
    func testNothingPassesOnceClosed() {
        var passed = 0
        let valve = Valve { passed += $0.count }
        valve.pass([1, 2])
        valve.close()
        valve.pass([3])
        XCTAssertEqual(passed, 2)
    }

    func testClosingWaitsForTheBufferBeingHandled() {
        let handling = DispatchSemaphore(value: 0)
        var finished = false
        let valve = Valve { _ in
            handling.signal()
            Thread.sleep(forTimeInterval: 0.1)
            finished = true
        }
        Thread.detachNewThread { valve.pass([1]) }
        handling.wait()
        valve.close()
        XCTAssertTrue(finished)
    }
}
