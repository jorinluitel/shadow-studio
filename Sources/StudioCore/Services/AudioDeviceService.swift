#if os(macOS)
import AudioToolbox
import CoreAudio
import Foundation

/// The Mac's microphones and speakers, so recording and playback can use a
/// chosen device instead of the system default.
public enum AudioDeviceService {
    public struct Device: Identifiable, Hashable, Sendable {
        public var id: AudioDeviceID
        /// Stable across restarts and replugging; what settings store.
        public var uid: String
        public var name: String
        public var hasInput: Bool
        public var hasOutput: Bool
        /// Built-in speakers (the mic can hear them).
        public var isBuiltInSpeaker: Bool
    }

    public static func devices() -> [Device] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName) else { return nil }
            let input = channelCount(id, scope: kAudioObjectPropertyScopeInput) > 0
            let output = channelCount(id, scope: kAudioObjectPropertyScopeOutput) > 0
            guard input || output else { return nil }
            let builtIn = transportType(id) == kAudioDeviceTransportTypeBuiltIn
            let speakerSource = output && builtIn && !(dataSourceName(id) ?? "").localizedCaseInsensitiveContains("headphone")
            return Device(id: id, uid: uid, name: name, hasInput: input, hasOutput: output, isBuiltInSpeaker: speakerSource)
        }
    }

    public static var inputDevices: [Device] { devices().filter(\.hasInput) }
    public static var outputDevices: [Device] { devices().filter(\.hasOutput) }

    public static func defaultDevice(input: Bool) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    /// The device with `uid` if it's connected, else nil (use the default).
    public static func device(uid: String?) -> Device? {
        guard let uid else { return nil }
        return devices().first { $0.uid == uid }
    }

    /// Points an engine's input or output audio unit at a device.
    @discardableResult
    public static func setDevice(_ id: AudioDeviceID, on unit: AudioUnit) -> Bool {
        var device = id
        return AudioUnitSetProperty(
            unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
            &device, UInt32(MemoryLayout<AudioDeviceID>.size)
        ) == noErr
    }

    /// Calls `handler` on the main queue when devices are plugged in or removed.
    /// Keep the returned token; pass it to `stopObserving`.
    public static func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AudioObjectPropertyListenerBlock {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        return block
    }

    // MARK: Properties

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func channelCount(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func transportType(_ id: AudioObjectID) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
        return value
    }

    /// "Internal Speakers" / "Headphones" for the built-in output.
    private static func dataSourceName(_ id: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var source: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &source) == noErr else { return nil }
        var name: Unmanaged<CFString>?
        let ok = withUnsafeMutablePointer(to: &source) { src in
            withUnsafeMutablePointer(to: &name) { dst in
                var translation = AudioValueTranslation(
                    mInputData: src, mInputDataSize: UInt32(MemoryLayout<UInt32>.size),
                    mOutputData: dst, mOutputDataSize: UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
                )
                var tSize = UInt32(MemoryLayout<AudioValueTranslation>.size)
                address.mSelector = kAudioDevicePropertyDataSourceNameForIDCFString
                return AudioObjectGetPropertyData(id, &address, 0, nil, &tSize, &translation) == noErr
            }
        }
        guard ok, let name else { return nil }
        return name.takeRetainedValue() as String
    }
}
#endif
