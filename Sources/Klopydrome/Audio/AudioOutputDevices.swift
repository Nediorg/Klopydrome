import CoreAudio
import Darwin
import Foundation
import Observation

struct AudioOutputDevice: Identifiable, Hashable {
    let uid: String
    let name: String

    var id: String { uid }
}

enum AudioOutputDevices {
    static func availableDevices() -> [AudioOutputDevice] {
        var seenUIDs = Set<String>()
        var devices: [AudioOutputDevice] = []
        for deviceID in liveOutputDeviceIDs() {
            guard !isHiddenDevice(deviceID),
                  let uid = stringProperty(kAudioDevicePropertyDeviceUID, on: deviceID),
                  !uid.isEmpty,
                  seenUIDs.insert(uid).inserted,
                  let name = stringProperty(kAudioObjectPropertyName, on: deviceID),
                  !name.isEmpty else {
                continue
            }
            devices.append(AudioOutputDevice(uid: uid, name: name))
        }
        return devices.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func mpvDeviceOption(for uid: String?) -> String {
        guard let uid, !uid.isEmpty else { return "auto" }
        return "coreaudio/\(uid)"
    }

    static func resolvedMPVDeviceOption(for uid: String?) -> String {
        guard let uid, !uid.isEmpty,
              let id = deviceID(forUID: uid),
              isDeviceAlive(id),
              !isHiddenDevice(id),
              hasOutputChannels(deviceID: id),
              !(stringProperty(kAudioObjectPropertyName, on: id) ?? "").isEmpty else {
            return "auto"
        }
        return mpvDeviceOption(for: uid)
    }

    static func deviceName(for uid: String?) -> String? {
        guard let uid, !uid.isEmpty,
              let id = deviceID(forUID: uid),
              isDeviceAlive(id),
              !isHiddenDevice(id),
              hasOutputChannels(deviceID: id) else {
            return nil
        }
        return stringProperty(kAudioObjectPropertyName, on: id)
    }

    private static func deviceID(forUID uid: String) -> AudioDeviceID? {
        var cfUID = uid as CFString
        var deviceID: AudioDeviceID = 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { ptr in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                ptr,
                &size,
                &deviceID
            )
        }
        guard status == noErr, deviceID != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return deviceID
    }

    /// Works around upstream libmpv v0.41.0 (`ao_coreaudio_utils.c:368`) passing `&pid`
    /// (`pid_t **`, 8 bytes) instead of `pid` (`pid_t *`, 4 bytes) to `kAudioDevicePropertyHogMode`.
    static func releaseHogModeIfHeld() {
        let currentPID = getpid()
        for deviceID in liveOutputDeviceIDs() {
            guard hogOwnerPID(on: deviceID) == currentPID else { continue }
            enableMixingIfSettable(on: deviceID)
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyHogMode,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var unlockPID: pid_t = -1
            let size = UInt32(MemoryLayout<pid_t>.size)
            _ = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &unlockPID)
        }
    }

    private static func liveOutputDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.stride
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &dataSize, &deviceIDs) == noErr else {
            return []
        }

        return deviceIDs.filter { isDeviceAlive($0) && hasOutputChannels(deviceID: $0) }
    }

    private static func isDeviceAlive(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 1
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &alive) == noErr else {
            return true
        }
        return alive != 0
    }

    private static func isHiddenDevice(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIsHidden,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var hidden: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &hidden) == noErr else {
            return false
        }
        return hidden != 0
    }

    private static func hogOwnerPID(on deviceID: AudioDeviceID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &pid) == noErr else {
            return nil
        }
        return pid
    }

    private static func enableMixingIfSettable(on deviceID: AudioDeviceID) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertySupportsMixing,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr,
              settable.boolValue else {
            return
        }
        var enable: UInt32 = 1
        let size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &enable)
    }

    private static func hasOutputChannels(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return false
        }
        let rawBuffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawBuffer.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawBuffer) == noErr else {
            return false
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(
            rawBuffer.assumingMemoryBound(to: AudioBufferList.self)
        )
        return bufferList.contains { $0.mNumberChannels > 0 }
    }

    private static func stringProperty(
        _ selector: AudioObjectPropertySelector,
        on deviceID: AudioDeviceID
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr, let cfString = value?.takeRetainedValue() else { return nil }
        return cfString as String
    }
}

@MainActor
@Observable
final class AudioOutputDeviceMonitor {
    private(set) var devices: [AudioOutputDevice] = []
    @ObservationIgnored private var listenerBlock: AudioObjectPropertyListenerBlock?

    func start() {
        refresh()
        guard listenerBlock == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
        if status == noErr {
            listenerBlock = block
        }
    }

    func stop() {
        guard let block = listenerBlock else { return }
        Self.removeDeviceListener(block)
        listenerBlock = nil
    }

    func refresh() {
        devices = AudioOutputDevices.availableDevices()
    }

    deinit {
        if let block = listenerBlock {
            Self.removeDeviceListener(block)
        }
    }

    private nonisolated static func removeDeviceListener(_ block: @escaping AudioObjectPropertyListenerBlock) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
    }
}
