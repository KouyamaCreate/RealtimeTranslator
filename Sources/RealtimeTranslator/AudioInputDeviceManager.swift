import CoreAudio
import Foundation

enum AudioInputDeviceManagerError: LocalizedError {
    case deviceLookupFailed
    case unableToSwitchDefaultInput(OSStatus)

    var errorDescription: String? {
        switch self {
        case .deviceLookupFailed:
            return "入力デバイスを見つけられませんでした。"
        case let .unableToSwitchDefaultInput(status):
            return "入力デバイスを切り替えられませんでした。OSStatus=\(status)"
        }
    }
}

enum AudioInputDeviceManager {
    static func inputDevices() -> [AudioInputDeviceOption] {
        deviceIDs()
            .filter(hasInputChannels(_:))
            .compactMap { deviceID in
                guard
                    let id = stringProperty(
                        selector: kAudioDevicePropertyDeviceUID,
                        deviceID: deviceID
                    ),
                    let name = stringProperty(
                        selector: kAudioObjectPropertyName,
                        deviceID: deviceID
                    )
                else {
                    return nil
                }
                return AudioInputDeviceOption(id: id, name: name)
            }
            .sorted { lhs, rhs in
                lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    static func defaultInputDeviceID() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var propertySize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &propertySize,
            &deviceID
        )
        guard status == noErr else {
            return nil
        }
        return stringProperty(selector: kAudioDevicePropertyDeviceUID, deviceID: deviceID)
    }

    static func setDefaultInputDevice(id: String) throws {
        guard let deviceID = deviceID(for: id) else {
            throw AudioInputDeviceManagerError.deviceLookupFailed
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutableDeviceID = deviceID
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &mutableDeviceID
        )
        guard status == noErr else {
            throw AudioInputDeviceManagerError.unableToSwitchDefaultInput(status)
        }
    }

    private static func deviceID(for id: String) -> AudioDeviceID? {
        deviceIDs().first { deviceID in
            stringProperty(selector: kAudioDevicePropertyDeviceUID, deviceID: deviceID) == id
        }
    }

    private static func deviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var propertySize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &propertySize
        )
        guard sizeStatus == noErr else {
            return []
        }

        let count = Int(propertySize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = Array(repeating: AudioDeviceID(0), count: count)
        let dataStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &propertySize,
            &deviceIDs
        )
        guard dataStatus == noErr else {
            return []
        }
        return deviceIDs
    }

    private static func hasInputChannels(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var propertySize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &propertySize)
        guard sizeStatus == noErr, propertySize > 0 else {
            return false
        }

        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(propertySize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer {
            rawPointer.deallocate()
        }

        let dataStatus = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &propertySize,
            rawPointer
        )
        guard dataStatus == noErr else {
            return false
        }

        let bufferListPointer = rawPointer.bindMemory(to: AudioBufferList.self, capacity: 1)
        let audioBuffers = UnsafeMutableAudioBufferListPointer(bufferListPointer)
        let channelCount = audioBuffers.reduce(0) { partialResult, buffer in
            partialResult + Int(buffer.mNumberChannels)
        }
        return channelCount > 0
    }

    private static func stringProperty(
        selector: AudioObjectPropertySelector,
        deviceID: AudioDeviceID
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var propertySize = UInt32(MemoryLayout<CFString>.size)
        var value: CFString = "" as CFString
        let status = withUnsafeMutablePointer(to: &value) { valuePointer in
            AudioObjectGetPropertyData(
                deviceID,
                &address,
                0,
                nil,
                &propertySize,
                valuePointer
            )
        }
        guard status == noErr else {
            return nil
        }
        return value as String
    }
}
