/// Where a stream's samples sit on the meeting's shared clock, in 16 kHz samples.
///
/// Late audio and missing audio look the same when the first late buffer arrives, so a hole is only counted after the
/// capture said it was closed. Taking a mere stall for a hole would cut the sentence and count that time twice.
public struct CaptureTimeline {
    /// Clock position of the stream's sample zero, as of the latest buffer.
    public private(set) var origin = 0
    private var fed = 0
    private var closed = false

    public init() {}

    /// The capture was closed: nothing is recorded until the next buffer.
    public mutating func close() { closed = true }

    /// `position` is the clock when the last of `count` samples arrived. Returns how many samples were never recorded
    /// before them.
    public mutating func add(_ count: Int, position: Int) -> Int {
        let missing = closed && fed > 0 ? max(position - count - fed - origin, 0) : 0
        closed = false
        fed += missing + count
        origin = position - fed
        return missing
    }
}
