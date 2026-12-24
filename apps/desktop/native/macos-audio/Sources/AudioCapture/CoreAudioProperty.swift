import CoreAudio
import Foundation

/// What both captures need to follow the default device.
enum CoreAudioProperty {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    /// For the life of the process: a Swift closure becomes a new block each time it is passed, so Core Audio could
    /// not match it again to remove it. Register once per object and hold the object weakly.
    static func onChange(_ selector: AudioObjectPropertySelector, queue: DispatchQueue, _ body: @escaping () -> Void) throws {
        var address = address(selector)
        let status = AudioObjectAddPropertyListenerBlock(system, &address, queue) { _, _ in body() }
        guard status == noErr else { throw CaptureError.coreAudio("device listener", status) }
    }

    static func defaultDevice(_ selector: AudioObjectPropertySelector) throws -> AudioObjectID {
        var address = address(selector)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &address, 0, nil, &size, &device)
        guard status == noErr, device != kAudioObjectUnknown else { throw CaptureError.coreAudio("default device", status) }
        return device
    }
}
