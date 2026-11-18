import AwakeCore
import Foundation

#if canImport(IOKit)
import IOKit.pwr_mgt

/// The documented `PreventSystemSleep` assertion type string. Spelled out
/// because the header constant is not consistently exposed to Swift.
private let preventSystemSleepType = "PreventSystemSleep"

/// IOKit power assertions. This file is compiled only where IOKit exists, so
/// Linux `swift test` never type-checks the calls below.
///
/// `create` returns an assertion ID and does not retain it. The caller keeps
/// that ID for the whole session and passes it to `release` when the session
/// ends. Dropping the ID on the floor leaks the assertion until this process
/// exits. Releasing it from a short-lived object's `deinit` drops it as soon
/// as the menu closes. `PreventUserIdleSystemSleep` and
/// `PreventUserIdleDisplaySleep` do not keep a closed laptop awake.
public final class IOKitPowerAssertionBackend: PowerAssertionBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var userActivityID: IOPMAssertionID = 0
    private var hasUserActivityID = false

    public init() {}

    public func create(kind: AssertionKind, details: String, timeout: TimeInterval?) throws -> UInt32 {
        let properties = NSMutableDictionary()
        properties[kIOPMAssertionTypeKey] = assertionType(kind)
        properties[kIOPMAssertionNameKey] = Policy.assertionName as CFString
        properties[kIOPMAssertionDetailsKey] = details as CFString
        properties[kIOPMAssertionLevelKey] = NSNumber(value: UInt32(kIOPMAssertionLevelOn))
        if let timeout {
            properties[kIOPMAssertionTimeoutKey] = NSNumber(value: timeout)
            properties[kIOPMAssertionTimeoutActionKey] = kIOPMAssertionTimeoutActionRelease as CFString
        }
        var assertionID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithProperties(properties, &assertionID)
        guard result == kIOReturnSuccess else {
            throw AssertionBackendError("IOPMAssertionCreateWithProperties returned \(hex(result))")
        }
        return assertionID
    }

    public func setDetails(id: UInt32, details: String) throws {
        try check(IOPMAssertionSetProperty(id, kIOPMAssertionDetailsKey as CFString, details as CFString), "set details")
    }

    public func setTimeout(id: UInt32, seconds: TimeInterval) throws {
        let number = NSNumber(value: seconds)
        try check(IOPMAssertionSetProperty(id, kIOPMAssertionTimeoutKey as CFString, number), "set timeout")
    }

    public func reportedTimeout(id: UInt32) -> TimeInterval? {
        guard let copied = IOPMAssertionCopyProperties(id) else { return nil }
        let dictionary = copied.takeRetainedValue() as NSDictionary
        let value = dictionary[kIOPMAssertionTimeoutKey] ?? dictionary["TimeoutSeconds"]
        return (value as? NSNumber)?.doubleValue
    }

    public func release(id: UInt32) throws {
        try check(IOPMAssertionRelease(id), "release")
    }

    public func isHeld(id: UInt32) -> Bool {
        IOPMAssertionCopyProperties(id) != nil
    }

    public func declareUserActivity() throws {
        lock.lock()
        defer { lock.unlock() }
        var assertionID: IOPMAssertionID = hasUserActivityID ? userActivityID : 0
        let result = IOPMAssertionDeclareUserActivity(
            Policy.assertionName as CFString,
            kIOPMUserActiveLocal,
            &assertionID
        )
        guard result == kIOReturnSuccess else {
            throw AssertionBackendError("IOPMAssertionDeclareUserActivity returned \(hex(result))")
        }
        userActivityID = assertionID
        hasUserActivityID = true
    }

    public func endUserActivity() throws {
        lock.lock()
        let assertionID = userActivityID
        let held = hasUserActivityID
        lock.unlock()
        guard held else { return }
        try check(IOPMAssertionRelease(assertionID), "release user activity")
        lock.lock()
        hasUserActivityID = false
        userActivityID = 0
        lock.unlock()
    }

    private func assertionType(_ kind: AssertionKind) -> CFString {
        switch kind {
        case .preventUserIdleSystemSleep:
            return kIOPMAssertPreventUserIdleSystemSleep as CFString
        case .preventUserIdleDisplaySleep:
            return kIOPMAssertPreventUserIdleDisplaySleep as CFString
        case .preventSystemSleep:
            return preventSystemSleepType as CFString
        }
    }

    private func check(_ result: IOReturn, _ action: String) throws {
        guard result == kIOReturnSuccess else {
            throw AssertionBackendError("\(action) returned \(hex(result))")
        }
    }

    private func hex(_ result: IOReturn) -> String {
        String(format: "0x%08x", UInt32(bitPattern: result))
    }
}
#else
public enum IOKitPowerAssertionBackendUnavailable {
    public static let reason = "IOKit power assertions are only available on macOS"
}
#endif
