import AVFoundation
import CoreAudio

/// Captures the user's own voice from the default input device. Needs the Microphone permission.
/// While it runs it follows the default input device and its format, for example when a headset connects.
public final class MicCapture {
    /// The Microphone permission as the sidecar reports it; `undetermined` means macOS has not asked yet.
    public enum Authorization: String, Sendable {
        case authorized, denied, undetermined
    }

    private var engine: AVAudioEngine?
    private var valve: Valve?
    private var inputDevice = AudioObjectID(kAudioObjectUnknown)
    private var tappedFormat: AVAudioFormat?
    private var onSamples: (@Sendable ([Int16]) -> Void)?  // set while the microphone is meant to be on
    private var onClosed: (@Sendable () -> Void)?
    private var listening = false
    private var configurationObserver: NSObjectProtocol?
    /// Opening, closing and rebuilding, one at a time.
    private let control = DispatchQueue(label: "cuelingo.mic-capture")
    private lazy var reopener = Reopener(queue: control) { [weak self] in try self?.reopenIfChanged() ?? false }

    public init() {}

    public static func authorization() -> Authorization {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .authorized
        case .denied, .restricted: return .denied
        default: return .undetermined
        }
    }

    /// Shows macOS's own permission dialog when the state is still `undetermined` and waits for the answer.
    /// With any other state it just returns it, so it is safe to call more than once.
    public static func requestAccess() async -> Authorization {
        if authorization() == .undetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        return authorization()
    }

    /// Safe to call again after `stop()` (the microphone can be switched off and on during a meeting);
    /// calling it while already running does nothing. `onFailure` is called once when the microphone could not be
    /// reopened after the input device changed, `onRecovery` when it runs again after that.
    /// `onClosed` is called each time a device change interrupts the recording, before it goes on.
    public func start(
        onFailure: (@Sendable (Error) -> Void)? = nil, onRecovery: (@Sendable () -> Void)? = nil,
        onClosed: (@Sendable () -> Void)? = nil,
        onSamples: @escaping @Sendable ([Int16]) -> Void
    ) throws {
        try control.sync {
            guard self.onSamples == nil else { return }
            if !listening {
                try CoreAudioProperty.onChange(kAudioHardwarePropertyDefaultInputDevice, queue: control) {
                    [weak self] in self?.reopener.changed()
                }
                listening = true
            }
            reopener.reset()
            reopener.onFailure = onFailure
            reopener.onRecovery = onRecovery
            self.onClosed = onClosed
            do { try open(onSamples) } catch {
                close()
                throw error
            }
            self.onSamples = onSamples
        }
    }

    public func stop() {
        control.sync {
            onSamples = nil  // a reopening still waiting on `control` sees this and leaves the microphone off
            close()
        }
    }

    /// On `control`. Starting an engine can itself report a configuration change, so a capture that is still
    /// running on the right device with the right format is left alone.
    private func reopenIfChanged() throws -> Bool {
        guard let onSamples else { return false }
        if let engine, engine.isRunning, engine.inputNode.outputFormat(forBus: 0) == tappedFormat,
            let device = try? CoreAudioProperty.defaultDevice(kAudioHardwarePropertyDefaultInputDevice),
            device == inputDevice { return false }
        close()
        onClosed?()
        do { try open(onSamples) } catch {
            close()
            throw error
        }
        return true
    }

    /// A new engine each time: an engine keeps the format of the device it was first used with.
    private func open(_ onSamples: @escaping @Sendable ([Int16]) -> Void) throws {
        inputDevice = try CoreAudioProperty.defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CaptureError.format("unsupported mic format")
        }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            // Hop off the engine's own thread before touching it.
            guard let self else { return }
            self.control.async { [weak self] in self?.reopener.changed() }
        }
        // No format here: naming one that a headset changes in this instant raises an Objective-C exception, which
        // Swift cannot catch. The buffers say what they are.
        let valve = Valve(onSamples)
        self.valve = valve
        var resampler: (format: AVAudioFormat, resampler: Resampler)?
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            if resampler?.format != buffer.format {
                resampler = Resampler(from: buffer.format).map { (buffer.format, $0) }
            }
            guard let samples = resampler?.resampler.convert(buffer) else { return }
            if !samples.isEmpty { valve.pass(samples) }
        }
        tappedFormat = format
        try engine.start()
    }

    private func close() {
        valve?.close()
        valve = nil
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        if tappedFormat != nil { engine?.inputNode.removeTap(onBus: 0) }
        engine?.stop()
        engine = nil
        tappedFormat = nil
    }
}
