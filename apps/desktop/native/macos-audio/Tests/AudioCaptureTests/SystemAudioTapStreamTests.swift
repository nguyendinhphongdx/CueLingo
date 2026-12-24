import AVFoundation
import XCTest

@testable import AudioCapture

final class SystemAudioTapStreamTests: XCTestCase {
    /// What a Core Audio tap reports for a headset that has dropped to 16 kHz: still 48 kHz.
    private let reported = AudioStreamBasicDescription(
        mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32,
        mReserved: 0)

    private func seconds(framesPerSecond: AVAudioFrameCount, rate: Double) throws -> Double {
        let stream = try SystemAudioTap.Stream(reported, rate: rate)
        var samples = 0
        for _ in 0..<100 {
            let buffer = try XCTUnwrap(
                AVAudioPCMBuffer(pcmFormat: stream.format, frameCapacity: framesPerSecond / 100))
            buffer.frameLength = framesPerSecond / 100
            samples += stream.resampler.convert(buffer).count
        }
        return Double(samples) / 16_000
    }

    func testOneSecondStaysOneSecondAtTheHeadsetRate() throws {
        XCTAssertEqual(try seconds(framesPerSecond: 16_000, rate: 16_000), 1, accuracy: 0.02)
    }

    func testOneSecondStaysOneSecondAtTheUsualRate() throws {
        XCTAssertEqual(try seconds(framesPerSecond: 48_000, rate: 48_000), 1, accuracy: 0.02)
    }

    func testAnUnknownRateIsAnError() {
        XCTAssertThrowsError(try SystemAudioTap.Stream(reported, rate: 0))
    }
}
