import Foundation

/// Lets samples through until it is closed. `close()` waits for a buffer being handled, and none follows it, so audio
/// from before a device change can never be taken for audio from after it.
final class Valve: @unchecked Sendable {
    private let lock = NSLock()
    private var onSamples: (([Int16]) -> Void)?

    init(_ onSamples: @escaping ([Int16]) -> Void) { self.onSamples = onSamples }

    func pass(_ samples: [Int16]) {
        lock.lock()
        defer { lock.unlock() }
        onSamples?(samples)
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        onSamples = nil
    }
}
