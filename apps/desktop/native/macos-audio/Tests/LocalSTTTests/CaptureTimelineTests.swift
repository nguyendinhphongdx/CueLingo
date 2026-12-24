import XCTest

@testable import LocalSTT

final class CaptureTimelineTests: XCTestCase {
    private let buffer = 320

    /// Feeds `count` buffers arriving on time from `start`; returns the samples reported missing.
    private func play(_ timeline: inout CaptureTimeline, from start: Int, count: Int) -> Int {
        (1...count).reduce(0) { $0 + timeline.add(buffer, position: start + $1 * buffer) }
    }

    func testAStallFollowedByItsBuffersAllAtOnceLosesNoTime() {
        var timeline = CaptureTimeline()
        XCTAssertEqual(play(&timeline, from: 1_000, count: 50), 0)
        let late = 1_000 + 90 * buffer  // 40 buffers, 800 ms, delivered together
        for _ in 0..<40 { XCTAssertEqual(timeline.add(buffer, position: late), 0) }
        XCTAssertEqual(timeline.origin, 1_000)
    }

    func testTimeWhileTheCaptureWasClosedIsCountedOnce() {
        var timeline = CaptureTimeline()
        _ = play(&timeline, from: 1_000, count: 50)
        timeline.close()
        let reopened = 1_000 + 50 * buffer + 16_000
        XCTAssertEqual(play(&timeline, from: reopened, count: 50), 16_000)
        XCTAssertEqual(timeline.origin, 1_000)
    }

    func testAStreamStartsAtItsFirstSampleHoweverLateThatIs() {
        var timeline = CaptureTimeline()
        timeline.close()
        XCTAssertEqual(timeline.add(buffer, position: 50_000), 0)
        XCTAssertEqual(timeline.origin, 50_000 - buffer)
    }
}
