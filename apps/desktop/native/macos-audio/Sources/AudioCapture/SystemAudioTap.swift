import AVFoundation
import CoreAudio

public enum CaptureError: Error, CustomStringConvertible {
    case coreAudio(String, OSStatus)
    case format(String)

    public var description: String {
        switch self {
        case .coreAudio(let what, let status): return "\(what) failed (OSStatus \(status))"
        case .format(let what): return what
        }
    }
}

/// Captures everything the Mac plays (the other people in a call) through a Core Audio process tap.
/// Needs macOS 14.2+ and the "System Audio Recording" permission.
///
/// Keeps working when the output changes during a meeting. Opening the microphone of a Bluetooth headset drops the
/// headset from 48 kHz to 16 kHz, and frames then arrive at the new rate while the tap still reports the old one,
/// so the rate comes from the aggregate device and is followed. A new output device rebuilds the capture.
public final class SystemAudioTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var outputDevice = AudioObjectID(kAudioObjectUnknown)
    private var onSamples: (@Sendable ([Int16]) -> Void)?
    private var onClosed: (@Sendable () -> Void)?
    private var listening = false
    /// Audio callbacks and rate changes, in order, so a resampler is never replaced while it converts.
    private let queue = DispatchQueue(label: "cuelingo.system-tap", qos: .userInteractive)
    /// Opening, closing and rebuilding, one at a time.
    private let control = DispatchQueue(label: "cuelingo.system-tap.control")
    private lazy var reopener = Reopener(queue: control) { [weak self] in try self?.reopenIfChanged() ?? false }

    public init() {}

    /// `onSamples` is called on an audio queue with 16 kHz mono Int16 samples. `onFailure` is called once when capture
    /// could not be reopened after the output device changed, `onRecovery` when it runs again after that.
    /// `onClosed` is called each time a device change interrupts the recording, before it goes on.
    public func start(
        onFailure: (@Sendable (Error) -> Void)? = nil, onRecovery: (@Sendable () -> Void)? = nil,
        onClosed: (@Sendable () -> Void)? = nil,
        onSamples: @escaping @Sendable ([Int16]) -> Void
    ) throws {
        try control.sync {
            if !listening {
                try CoreAudioProperty.onChange(kAudioHardwarePropertyDefaultSystemOutputDevice, queue: control) {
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
            onSamples = nil  // a reopening still waiting on `control` sees this and does nothing
            close()
        }
    }

    /// On `control`. macOS repeats its event, so an unchanged device is ignored.
    private func reopenIfChanged() throws -> Bool {
        guard let onSamples else { return false }
        if let device = try? CoreAudioProperty.defaultDevice(kAudioHardwarePropertyDefaultSystemOutputDevice),
            device == outputDevice { return false }
        close()
        onClosed?()
        do { try open(onSamples) } catch {
            close()
            throw error
        }
        return true
    }

    private func open(_ onSamples: @escaping @Sendable ([Int16]) -> Void) throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "CueLingo system audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { throw CaptureError.coreAudio("AudioHardwareCreateProcessTap", status) }

        let device = try CoreAudioProperty.defaultDevice(kAudioHardwarePropertyDefaultSystemOutputDevice)
        let outputUID = try Self.uid(of: device)
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "CueLingo tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                ]
            ],
        ]
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard status == noErr else { throw CaptureError.coreAudio("AudioHardwareCreateAggregateDevice", status) }

        let tapped = try Self.tapFormat(tapID)
        let aggregateID = aggregateID
        var stream = try Stream(tapped, rate: Self.sampleRate(of: aggregateID))  // only touched on `queue` from here on
        var rateAddress = CoreAudioProperty.address(kAudioDevicePropertyNominalSampleRate)
        let followRate = {
            guard let rate = try? Self.sampleRate(of: aggregateID), rate != stream.format.sampleRate,
                let changed = try? Stream(tapped, rate: rate)
            else { return }
            stream = changed
        }
        // Goes away with the aggregate device.
        status = AudioObjectAddPropertyListenerBlock(aggregateID, &rateAddress, queue) { _, _ in followRate() }
        guard status == noErr else { throw CaptureError.coreAudio("sample rate listener", status) }
        queue.sync(execute: followRate)  // it may have changed just before the listener was there

        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, _, _, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: stream.format, bufferListNoCopy: input) else { return }
            let samples = stream.resampler.convert(buffer)
            if !samples.isEmpty { onSamples(samples) }
        }
        guard status == noErr else { throw CaptureError.coreAudio("AudioDeviceCreateIOProcIDWithBlock", status) }
        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw CaptureError.coreAudio("AudioDeviceStart", status) }
        outputDevice = device
    }

    private func close() {
        if let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
            queue.sync {}  // buffers already on their way still belong to the time before
        }
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        outputDevice = AudioObjectID(kAudioObjectUnknown)
    }

    /// The tap's layout at the rate the frames really arrive.
    struct Stream {
        let format: AVAudioFormat
        let resampler: Resampler

        init(_ tapped: AudioStreamBasicDescription, rate: Double) throws {
            var asbd = tapped
            asbd.mSampleRate = rate
            guard rate > 0, let format = AVAudioFormat(streamDescription: &asbd), let resampler = Resampler(from: format)
            else { throw CaptureError.format("unsupported tap format") }
            self.format = format
            self.resampler = resampler
        }
    }

    private static func uid(of device: AudioObjectID) throws -> String {
        var address = CoreAudioProperty.address(kAudioDevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid)
        guard status == noErr, let uid else { throw CaptureError.coreAudio("output device UID", status) }
        return uid.takeRetainedValue() as String
    }

    private static func sampleRate(of device: AudioObjectID) throws -> Double {
        var address = CoreAudioProperty.address(kAudioDevicePropertyNominalSampleRate)
        var rate = 0.0
        var size = UInt32(MemoryLayout<Double>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate)
        guard status == noErr else { throw CaptureError.coreAudio("device sample rate", status) }
        return rate
    }

    private static func tapFormat(_ tap: AudioObjectID) throws -> AudioStreamBasicDescription {
        var address = CoreAudioProperty.address(kAudioTapPropertyFormat)
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &asbd)
        guard status == noErr else { throw CaptureError.coreAudio("tap format", status) }
        return asbd
    }
}
