import CoreAudio
import Foundation

/// An error from a Core Audio call, with the step that failed.
public struct CoreAudioError: Error, CustomStringConvertible {
    public let status: OSStatus
    public let step: String

    public var description: String {
        "\(step) failed: \(fourCharCode(status))"
    }
}

/// Renders an `OSStatus` as its four-character code when it is printable, otherwise as a number.
public func fourCharCode(_ status: OSStatus) -> String {
    let bytes = withUnsafeBytes(of: UInt32(bitPattern: status).bigEndian) {
        Array($0)
    }
    if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
        return "'\(String(decoding: bytes, as: UTF8.self))'"
    }
    return "\(status)"
}

public func check(_ status: OSStatus, _ step: String) throws {
    if status != noErr {
        throw CoreAudioError(status: status, step: step)
    }
}

/// Thin wrappers around the Core Audio HAL property API. Every getter returns `nil` or an empty
/// value on failure: objects routinely vanish between listing and reading (a process quits), so
/// a failed read is normal, not exceptional.
public enum HAL {
    public static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    public static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    public static func read<Value: BitwiseCopyable>(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        initial: Value
    ) -> Value? {
        var propertyAddress = address(selector, scope: scope)
        var value = initial
        var size = UInt32(MemoryLayout<Value>.size)
        let status = AudioObjectGetPropertyData(object, &propertyAddress, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    public static func readArray<Element>(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        of _: Element.Type
    ) -> [Element] {
        var propertyAddress = address(selector, scope: scope)
        var size: UInt32 = 0
        guard
            AudioObjectGetPropertyDataSize(object, &propertyAddress, 0, nil, &size) == noErr,
            size > 0
        else {
            return []
        }
        let count = Int(size) / MemoryLayout<Element>.stride
        let result = [Element](unsafeUninitializedCapacity: count) { buffer, initializedCount in
            let status = AudioObjectGetPropertyData(
                object,
                &propertyAddress,
                0,
                nil,
                &size,
                buffer.baseAddress!
            )
            initializedCount = status == noErr ? Int(size) / MemoryLayout<Element>.stride : 0
        }
        return result
    }

    public static func readString(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> String? {
        var propertyAddress = address(selector, scope: scope)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard
            AudioObjectGetPropertyData(object, &propertyAddress, 0, nil, &size, &value) == noErr,
            let string = value?.takeRetainedValue() as String?,
            !string.isEmpty
        else {
            return nil
        }
        return string
    }

    public static func write<Value: BitwiseCopyable>(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        _ value: Value
    ) throws {
        var propertyAddress = address(selector, scope: scope)
        var mutableValue = value
        try check(
            AudioObjectSetPropertyData(
                object,
                &propertyAddress,
                0,
                nil,
                UInt32(MemoryLayout<Value>.size),
                &mutableValue
            ),
            "Set property \(fourCharCode(OSStatus(bitPattern: selector)))"
        )
    }

    public static func processObjects() -> [AudioObjectID] {
        readArray(systemObject, kAudioHardwarePropertyProcessObjectList, of: AudioObjectID.self)
    }

    public static func pid(ofProcess process: AudioObjectID) -> pid_t? {
        read(process, kAudioProcessPropertyPID, initial: pid_t(-1)).flatMap { $0 > 0 ? $0 : nil }
    }

    public static func isRunningOutput(_ process: AudioObjectID) -> Bool {
        (read(process, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0)) ?? 0) != 0
    }

    public static func isRunningInput(_ process: AudioObjectID) -> Bool {
        (read(process, kAudioProcessPropertyIsRunningInput, initial: UInt32(0)) ?? 0) != 0
    }

    public static func processObject(forPID pid: pid_t) -> AudioObjectID? {
        var propertyAddress = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var qualifier = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            systemObject,
            &propertyAddress,
            UInt32(MemoryLayout<pid_t>.size),
            &qualifier,
            &size,
            &object
        )
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    public static func deviceIDs() -> [AudioDeviceID] {
        readArray(systemObject, kAudioHardwarePropertyDevices, of: AudioDeviceID.self)
    }

    public static func device(forUID uid: String) -> AudioDeviceID? {
        var propertyAddress = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { qualifier in
            AudioObjectGetPropertyData(
                systemObject,
                &propertyAddress,
                UInt32(MemoryLayout<CFString>.size),
                qualifier,
                &size,
                &device
            )
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    public static func uid(ofDevice device: AudioDeviceID) -> String? {
        readString(device, kAudioDevicePropertyDeviceUID)
    }

    public static func name(ofObject object: AudioObjectID) -> String? {
        readString(object, kAudioObjectPropertyName)
    }

    public static func streams(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> [AudioStreamID] {
        readArray(device, kAudioDevicePropertyStreams, scope: scope, of: AudioStreamID.self)
    }

    public static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        read(systemObject, selector, initial: AudioDeviceID(kAudioObjectUnknown))
            .flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    public static func setDefaultDevice(_ selector: AudioObjectPropertySelector, to device: AudioDeviceID) throws {
        try write(systemObject, selector, device)
    }

    public static func iconPath(ofDevice device: AudioDeviceID) -> String? {
        var propertyAddress = address(kAudioDevicePropertyIcon)
        var value: Unmanaged<CFURL>?
        var size = UInt32(MemoryLayout<Unmanaged<CFURL>?>.size)
        guard
            AudioObjectGetPropertyData(device, &propertyAddress, 0, nil, &size, &value) == noErr,
            let url = value?.takeRetainedValue() as URL?
        else {
            return nil
        }
        return url.path
    }

    public static func nominalSampleRate(_ device: AudioDeviceID) -> Double? {
        read(device, kAudioDevicePropertyNominalSampleRate, initial: Float64(0))
    }

    public static func isHidden(_ device: AudioDeviceID) -> Bool {
        (read(device, kAudioDevicePropertyIsHidden, initial: UInt32(0)) ?? 0) != 0
    }

    public static func transportType(_ device: AudioDeviceID) -> UInt32 {
        read(device, kAudioDevicePropertyTransportType, initial: UInt32(0)) ?? 0
    }

    /// The running `coreaudiod` pid, read from the kernel process table so it works even if Core
    /// Audio's own `kAudioHardwarePropertyServiceRestarted` notification was missed.
    public static func coreAudioDaemonPID() -> pid_t? {
        var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&query, UInt32(query.count), nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        let count = size / MemoryLayout<kinfo_proc>.stride
        var entries = [kinfo_proc](repeating: kinfo_proc(), count: count)
        guard sysctl(&query, UInt32(query.count), &entries, &size, nil, 0) == 0 else {
            return nil
        }
        /** Any user can start a process named `coreaudiod`; only the real one runs as `_coreaudiod`. */
        guard let daemonUID = getpwnam("_coreaudiod")?.pointee.pw_uid else {
            return nil
        }
        return entries.prefix(size / MemoryLayout<kinfo_proc>.stride).first { entry in
            let name = withUnsafeBytes(of: entry.kp_proc.p_comm) { raw -> String in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            return entry.kp_proc.p_stat != SZOMB && entry.kp_eproc.e_ucred.cr_uid == daemonUID && name == "coreaudiod"
        }?.kp_proc.p_pid
    }

    /// Registers `handler` for changes to `selector` on `object`, delivered on `queue`. Returns a
    /// token whose `remove()` unregisters it. The same block instance is kept for removal: a new
    /// closure would not match the registered one and the removal would silently fail.
    public static func listen(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        queue: DispatchQueue,
        handler: @escaping @Sendable () -> Void
    ) -> ListenerToken {
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            handler()
        }
        var propertyAddress = address(selector, scope: scope)
        AudioObjectAddPropertyListenerBlock(object, &propertyAddress, queue, block)
        return ListenerToken(object: object, address: propertyAddress, queue: queue, block: block)
    }
}

public final class ListenerToken: @unchecked Sendable {
    let object: AudioObjectID
    let address: AudioObjectPropertyAddress
    let queue: DispatchQueue
    let block: AudioObjectPropertyListenerBlock
    private var isRemoved = false

    init(
        object: AudioObjectID,
        address: AudioObjectPropertyAddress,
        queue: DispatchQueue,
        block: @escaping AudioObjectPropertyListenerBlock
    ) {
        self.object = object
        self.address = address
        self.queue = queue
        self.block = block
    }

    public func remove() {
        guard !isRemoved else {
            return
        }
        isRemoved = true
        var mutableAddress = address
        AudioObjectRemovePropertyListenerBlock(object, &mutableAddress, queue, block)
    }

    deinit {
        remove()
    }
}
