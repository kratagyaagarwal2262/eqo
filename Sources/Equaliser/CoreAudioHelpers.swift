import AudioToolbox
import CoreAudio
import EQCore
import Foundation

struct AudioOutputDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let kind: OutputKind
}

enum CoreAudioError: LocalizedError {
    case status(OSStatus, String)

    var errorDescription: String? {
        switch self {
        case let .status(code, operation): "\(operation) failed (\(fourCharCode(code)))"
        }
    }
}

func check(_ status: OSStatus, _ operation: @autoclosure () -> String) throws {
    guard status == noErr else { throw CoreAudioError.status(status, operation()) }
}

/// Renders an OSStatus as its four-character code when it is one (e.g. 'who?'), else as a number.
func fourCharCode(_ status: OSStatus) -> String {
    let n = UInt32(bitPattern: status)
    let bytes = [24, 16, 8, 0].map { UInt8((n >> $0) & 0xFF) }
    if bytes.allSatisfy({ (0x20...0x7E).contains($0) }) {
        return "'" + String(decoding: bytes, as: UTF8.self) + "'"
    }
    return String(status)
}

/// Thin wrappers over the Core Audio HAL property API.
enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        initial: T
    ) throws -> T {
        var addr = address(selector, scope: scope)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        try check(AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value), "Reading audio property")
        return value
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func objectIDs(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var addr = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func hasOutputStreams(_ device: AudioObjectID) -> Bool {
        var addr = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr && size > 0
    }

    static func outputDevices() -> [AudioOutputDevice] {
        objectIDs(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard hasOutputStreams(id),
                  let uid = string(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix(TapEngine.aggregateUIDPrefix) else { return nil }
            let name = string(id, kAudioObjectPropertyName) ?? uid
            return AudioOutputDevice(id: id, uid: uid, name: name, kind: outputKind(id))
        }
    }

    static func outputKind(_ device: AudioObjectID) -> OutputKind {
        let transport = (try? get(device, kAudioDevicePropertyTransportType, initial: UInt32(0))) ?? 0
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return .display
        case kAudioDeviceTransportTypeAirPlay: return .airPlay
        default: return .other
        }
    }

    /// The selector behind the system volume slider (works for built-in, USB and Bluetooth devices).
    static let volumeSelector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume

    /// The device's volume slider position, 0…1, or nil if it has no software volume (e.g. HDMI).
    static func volume(_ device: AudioObjectID) -> Double? {
        var addr = address(volumeSelector, scope: kAudioObjectPropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr) else { return nil }
        return (try? get(device, volumeSelector, scope: kAudioObjectPropertyScopeOutput, initial: Float32(0))).map(Double.init)
    }

    static func defaultOutputDevice() -> AudioObjectID {
        (try? get(system, kAudioHardwarePropertyDefaultOutputDevice, initial: AudioObjectID(kAudioObjectUnknown)))
            ?? AudioObjectID(kAudioObjectUnknown)
    }

    static func setDefaultOutputDevice(_ device: AudioObjectID) throws {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var value = device
        try check(
            AudioObjectSetPropertyData(system, &addr, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &value),
            "Switching output device"
        )
    }

    /// Channel count of each stream in `scope`, in the order IO buffers arrive.
    static func streamChannelCounts(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> [Int] {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return [] }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
            .map { Int($0.mNumberChannels) }
    }

    /// Tells the HAL which input streams an IO proc actually reads, so unused ones
    /// (like a headset microphone) are never opened.
    static func setInputStreamUsage(_ device: AudioObjectID, ioProc: AudioDeviceIOProcID, enabled: [Bool]) throws {
        var addr = address(kAudioDevicePropertyIOProcStreamUsage, scope: kAudioObjectPropertyScopeInput)
        let flagsOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
        let size = max(flagsOffset + MemoryLayout<UInt32>.stride * enabled.count,
                       MemoryLayout<AudioHardwareIOProcStreamUsage>.size)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { raw.deallocate() }
        let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usage.pointee.mIOProc = unsafeBitCast(ioProc, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(enabled.count)
        let flags = (raw + flagsOffset).assumingMemoryBound(to: UInt32.self)
        for (index, on) in enabled.enumerated() { flags[index] = on ? 1 : 0 }
        try check(AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(size), raw), "Turning off the device's own inputs")
    }

    static func nominalSampleRate(_ device: AudioObjectID) -> Double? {
        try? get(device, kAudioDevicePropertyNominalSampleRate, initial: Float64(0))
    }

    /// The HAL's process object for `pid`, or kAudioObjectUnknown.
    static func processObject(for pid: pid_t) -> AudioObjectID {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid
        var result = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &addr, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &result)
        return status == noErr ? result : AudioObjectID(kAudioObjectUnknown)
    }
}

/// Calls `handler` on the main queue whenever a HAL property changes; stops when released.
final class PropertyListener {
    private let object: AudioObjectID
    private var addr: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock

    init?(
        object: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        handler: @escaping () -> Void
    ) {
        self.object = object
        self.addr = HAL.address(selector, scope: scope)
        self.block = { _, _ in handler() }
        guard AudioObjectAddPropertyListenerBlock(object, &addr, .main, block) == noErr else { return nil }
    }

    deinit {
        AudioObjectRemovePropertyListenerBlock(object, &addr, .main, block)
    }
}
