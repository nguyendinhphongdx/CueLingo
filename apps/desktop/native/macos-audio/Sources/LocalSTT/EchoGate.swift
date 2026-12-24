import Foundation

/// The last seconds of system audio on the meeting's shared clock, in memory only. Positions are 16 kHz samples
/// since the clock started. Port: `EchoReference` in `windows-audio/src/echo.rs`.
public final class EchoReference: @unchecked Sendable {
    /// Longest sentence (25 s in the cloud mode) plus room for the lag search.
    static let capacity = 30 * 16_000
    /// Buffers arrive with some jitter; only a longer hole means that nothing was playing or capture restarted.
    static let gap = 200 * 16
    /// The other way round, a stall whose buffers then came all at once or a fast device clock puts this ahead of the
    /// clock, where the echo would soon seem to come before its cause.
    static let ahead = 50 * 16

    private let lock = NSLock()
    private var samples: [Float] = []
    private var end = 0

    public init() {}

    /// `end` is the clock position at which the last sample of `chunk` arrived.
    public func append(_ chunk: [Int16], end arrival: Int) {
        lock.lock()
        defer { lock.unlock() }
        let start = arrival - chunk.count
        if samples.isEmpty || start - end > Self.capacity {
            samples = []
            end = start
        } else if start - end > Self.gap {
            samples.append(contentsOf: repeatElement(0, count: start - end))
            end = start
        }
        samples.append(contentsOf: chunk.map { Float($0) / 32768 })
        end += chunk.count
        if end - arrival > Self.ahead { end = arrival }
        // Trimmed in steps, so the array is not shifted on every buffer.
        if samples.count > Self.capacity + 16_000 { samples.removeFirst(samples.count - Self.capacity) }
    }

    /// `count` samples from `start`; zero where nothing was heard.
    func window(start: Int, count: Int) -> [Double] {
        lock.lock()
        defer { lock.unlock() }
        var out = [Double](repeating: 0, count: count)
        let first = end - samples.count
        let from = max(start, first)
        let to = min(start + count, end)
        if from < to { for position in from..<to { out[position - start] = Double(samples[position - first]) } }
        return out
    }
}

/// Tells whether a microphone sentence is only the loudspeaker heard again.
///
/// Second by second: find the delay at which the system audio shows up in the microphone (GCC-PHAT), fit the
/// loudspeaker-to-microphone path at that delay, and look at how much of the microphone it leaves unexplained, over the
/// whole second and in 50 ms steps so that a short "yes" is not lost in it. The delay alone is not enough, because it is
/// just as clear while the user talks over the loudspeaker. Anything the loudspeaker does not explain makes the whole
/// sentence the user's: a line too many beats losing their words.
///
/// Port: `EchoGate` in `windows-audio/src/echo.rs`; both run `native/fixtures/echo.json`.
public final class EchoGate: @unchecked Sendable {
    public enum Verdict: String { case own, echo, undecided }

    /// Measured on MacBook speakers: echo 158 or more, unrelated audio 16 at most.
    static let minPeak = 30.0
    /// Same recordings: echo alone 3 to 9 %, the user talking over it 66 to 83 %.
    static let maxUnexplained = 0.30
    static let block = 16_000
    /// A word over the echo: two steps of 50 ms in a row with this much left, at least half of what the microphone
    /// heard. In the prototype real echo never did this in 56 windows; without the pair, single clicks would.
    static let step = 800
    static let stepRms = 0.008
    static let stepShare = 0.5
    static let maxLag = 8_000
    /// The microphone's buffers can arrive a little before the system's. Much more than that is not an echo but the
    /// user's own voice coming back from the other side, and must not be dropped.
    static let maxLead = 800
    /// 50 ms of room, starting 10 ms before the delay found.
    static let taps = 800
    static let lead = 160
    static let fftSize = 65_536
    /// The segmenter's idea of voice, and the 100 ms of it that make a second worth judging.
    static let voiceRms = 0.012
    static let minVoicedFrames = 5
    static let silence = 1e-4

    private let reference: EchoReference
    private let lock = NSLock()
    private let fft = FFT(size: EchoGate.fftSize)
    // The sentence in progress. Its place on the clock is fixed the first time it is seen, so that later arrival
    // jitter does not move it against the delay already found.
    private var id: UUID?
    private var start = 0
    private var judged = 0
    private var lag: Int?
    private var own = false

    public init(reference: EchoReference) { self.reference = reference }

    /// `start` is the clock position of the first sample. A sentence still in progress is `undecided` until its first
    /// second is there. Once a sentence is the user's it stays so.
    public func judge(id: UUID, samples: [Float], start: Int, final: Bool) -> Verdict {
        lock.lock()
        defer { lock.unlock() }
        if id != self.id { (self.id, self.start, judged, lag, own) = (id, start, 0, nil, false) }
        if own { return .own }
        while judged + Self.block <= samples.count {
            if !explained(samples, from: judged, count: Self.block) { return keep() }
            judged += Self.block
        }
        if final {
            // The rest, stretched back to a full second when the sentence is that long.
            let from = max(0, samples.count - Self.block)
            if judged < samples.count, !explained(samples, from: from, count: samples.count - from) { return keep() }
            // Nothing loud enough to tell: not proven to be an echo.
            return lag == nil ? keep() : .echo
        }
        if lag != nil { return .echo }
        // Nobody was talking on the other side, so there is nothing to wait for.
        let around = reference.window(start: self.start - Self.maxLag, count: samples.count + Self.maxLag)
        return Self.rms(around) < Self.silence ? keep() : .undecided
    }

    private func keep() -> Verdict {
        own = true
        return .own
    }

    /// True when the loudspeaker accounts for these samples, or when there is no voice in them.
    private func explained(_ samples: [Float], from: Int, count: Int) -> Bool {
        let mic = samples[from..<(from + count)].map(Double.init)
        var voiced = 0
        for frame in stride(from: 0, to: count, by: 320) where Self.rms(mic[frame..<min(frame + 320, count)]) > Self.voiceRms {
            voiced += 1
        }
        guard voiced >= Self.minVoicedFrames else { return true }
        let position = start + from
        if lag == nil {
            let around = reference.window(start: position - Self.maxLag, count: count + Self.maxLag + Self.maxLead)
            guard Self.rms(around) >= Self.silence else { return false }
            let (peak, found) = delay(of: mic, in: around)
            guard peak >= Self.minPeak else { return false }
            lag = found
        }
        guard let lag else { return false }
        // Starts one filter length early, for what is still ringing when these samples begin.
        let played = reference.window(start: position - lag + Self.lead - Self.taps, count: count + Self.taps)
        guard Self.rms(played[Self.taps...]) >= Self.silence else { return false }
        let left = residual(of: mic, played: played)
        guard Self.energy(left) <= Self.maxUnexplained * Self.energy(mic) else { return false }
        var inARow = 0
        for from in stride(from: 0, through: count - Self.step, by: Self.step) {
            let range = from..<(from + Self.step)
            let rest = Self.rms(left[range])
            inARow = rest > Self.stepRms && rest > Self.stepShare * Self.rms(mic[range]) ? inARow + 1 : 0
            if inARow == 2 { return false }
        }
        return true
    }

    /// GCC-PHAT: how far the best delay stands out from the median, and that delay in samples.
    private func delay(of mic: [Double], in around: [Double]) -> (peak: Double, lag: Int) {
        let n = Self.fftSize
        var (re, im) = fft.pair(around, mic)
        // Spectra of the two real signals come out of one transform; conj(played) * mic, magnitude removed.
        var outRe = [Double](repeating: 0, count: n), outIm = outRe
        for k in 0..<n {
            let (x, y) = FFT.split(re, im, k)
            let r = x.re * y.re + x.im * y.im, i = x.re * y.im - x.im * y.re
            let size = (r * r + i * i).squareRoot() + 1e-9
            (outRe[k], outIm[k]) = (r / size, i / size)
        }
        (re, im) = (outRe, outIm)
        fft.inverse(&re, &im)
        // `around` starts maxLag early, so a delay of d puts the peak at d - maxLag.
        let values = (-(Self.maxLag + Self.maxLead)...0).map { abs(re[($0 + n) % n]) }
        var best = 0
        for index in values.indices where values[index] > values[best] { best = index }
        let median = values.sorted()[values.count / 2]
        return (values[best] / max(median, 1e-12), best - Self.maxLead)
    }

    /// What is left of the microphone after the best 50 ms filter over what was played (`taps` samples longer).
    private func residual(of mic: [Double], played: [Double]) -> [Double] {
        var (re, im) = fft.pair(Array(played[Self.taps...]), mic)
        // Autocorrelation in the real part and cross-correlation in the imaginary part of one inverse transform.
        var outRe = [Double](repeating: 0, count: Self.fftSize), outIm = outRe
        for k in 0..<Self.fftSize {
            let (x, y) = FFT.split(re, im, k)
            let r = x.re * y.re + x.im * y.im, i = x.re * y.im - x.im * y.re
            outRe[k] = x.re * x.re + x.im * x.im - i
            outIm[k] = r
        }
        (re, im) = (outRe, outIm)
        fft.inverse(&re, &im)
        var auto = Array(re[0..<Self.taps])
        let cross = Array(im[0..<Self.taps])
        auto[0] *= 1.001
        let filter = Self.solveToeplitz(auto, cross)
        (re, im) = fft.pair(played, filter)
        for k in 0..<Self.fftSize {
            let (x, h) = FFT.split(re, im, k)
            (outRe[k], outIm[k]) = (x.re * h.re - x.im * h.im, x.re * h.im + x.im * h.re)
        }
        fft.inverse(&outRe, &outIm)
        return mic.indices.map { mic[$0] - outRe[$0 + Self.taps] }
    }

    /// Levinson recursion for a symmetric Toeplitz system with first row `r`.
    static func solveToeplitz(_ r: [Double], _ y: [Double]) -> [Double] {
        let n = r.count
        var x = [Double](repeating: 0, count: n), a = x
        guard r[0] > 0 else { return x }
        a[0] = 1
        var error = r[0]
        x[0] = y[0] / r[0]
        for m in 1..<n {
            var sum = 0.0
            for i in 0..<m { sum += a[i] * r[m - i] }
            let k = -sum / error
            var (i, j) = (0, m)
            while i <= j {
                let (left, right) = (a[i], a[j])
                a[i] = left + k * right
                a[j] = right + k * left
                i += 1
                j -= 1
            }
            error *= 1 - k * k
            guard error > 0 else { return x }
            var predicted = 0.0
            for i in 0..<m { predicted += x[i] * r[m - i] }
            let step = (y[m] - predicted) / error
            for i in 0...m { x[i] += step * a[m - i] }
        }
        return x
    }

    static func energy(_ samples: [Double]) -> Double { samples.reduce(0) { $0 + $1 * $1 } }

    static func rms<S: Collection>(_ samples: S) -> Double where S.Element == Double {
        (samples.reduce(0) { $0 + $1 * $1 } / Double(max(samples.count, 1))).squareRoot()
    }
}

/// Plain radix-2 transform, written out so that the Swift and Rust sidecars compute the same thing.
struct FFT {
    let size: Int
    private let cosines: [Double]
    private let sines: [Double]

    init(size: Int) {
        self.size = size
        cosines = (0..<size / 2).map { cos(2 * .pi * Double($0) / Double(size)) }
        sines = (0..<size / 2).map { sin(2 * .pi * Double($0) / Double(size)) }
    }

    /// Transform of `a + i b`, zero-padded; `split` separates the two spectra.
    func pair(_ a: [Double], _ b: [Double]) -> (re: [Double], im: [Double]) {
        var re = a + [Double](repeating: 0, count: size - a.count)
        var im = b + [Double](repeating: 0, count: size - b.count)
        transform(&re, &im)
        return (re, im)
    }

    @inline(__always)
    static func split(_ re: [Double], _ im: [Double], _ k: Int) -> (a: (re: Double, im: Double), b: (re: Double, im: Double)) {
        let m = k == 0 ? 0 : re.count - k
        return (
            ((re[k] + re[m]) / 2, (im[k] - im[m]) / 2),
            ((im[k] + im[m]) / 2, (re[m] - re[k]) / 2)
        )
    }

    /// Swapping the parts turns the forward transform into the inverse.
    func inverse(_ re: inout [Double], _ im: inout [Double]) {
        transform(&im, &re)
        let scale = 1 / Double(size)
        for k in 0..<size {
            re[k] *= scale
            im[k] *= scale
        }
    }

    private func transform(_ reArray: inout [Double], _ imArray: inout [Double]) {
        reArray.withUnsafeMutableBufferPointer { re in
            imArray.withUnsafeMutableBufferPointer { im in
                cosines.withUnsafeBufferPointer { cosines in
                    sines.withUnsafeBufferPointer { sines in
                        var j = 0
                        for i in 1..<size {
                            var bit = size >> 1
                            while j & bit != 0 {
                                j ^= bit
                                bit >>= 1
                            }
                            j |= bit
                            if i < j {
                                re.swapAt(i, j)
                                im.swapAt(i, j)
                            }
                        }
                        var length = 2
                        while length <= size {
                            let half = length / 2, step = size / length
                            var base = 0
                            while base < size {
                                for k in 0..<half {
                                    let (c, s) = (cosines[k * step], sines[k * step])
                                    let (p, q) = (base + k, base + k + half)
                                    let r = re[q] * c + im[q] * s
                                    let i = im[q] * c - re[q] * s
                                    re[q] = re[p] - r
                                    im[q] = im[p] - i
                                    re[p] += r
                                    im[p] += i
                                }
                                base += length
                            }
                            length <<= 1
                        }
                    }
                }
            }
        }
    }
}
