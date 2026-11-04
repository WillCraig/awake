import AwakeCore
import Foundation

#if canImport(IOKit)
import IOKit.pwr_mgt

/// IOKit power assertions. This file is compiled only where IOKit exists, so
/// Linux `swift test` never type-checks the calls below.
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
            properties[kIOPMAssertionTimeoutActionKey] = kIOPMAssertionTimeoutActionRelease
        }
        var assertionID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithProperties(properties, &assertionID)
        guard result == kIOReturnSuccess else {
            throw AssertionBackendError("IOPMAssertionCreateWithProperties returned \(result)")
        }
        return assertionID
    }

    public func setDetails(id: UInt32, details: String) throws {
        try check(IOPMAssertionSetProperty(id, kIOPMAssertionDetailsKey, details as CFString), "set details")
    }

    public func setTimeout(id: UInt32, seconds: TimeInterval) throws {
        let number = NSNumber(value: seconds)
        try check(IOPMAssertionSetProperty(id, kIOPMAssertionTimeoutKey, number), "set timeout")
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
            throw AssertionBackendError("IOPMAssertionDeclareUserActivity returned \(result)")
        }
        userActivityID = assertionID
        hasUserActivityID = true
    }

    private func assertionType(_ kind: AssertionKind) -> CFString {
        switch kind {
        case .preventUserIdleSystemSleep:
            return kIOPMAssertPreventUserIdleSystemSleep
        case .preventUserIdleDisplaySleep:
            return kIOPMAssertPreventUserIdleDisplaySleep
        }
    }

    private func check(_ result: IOReturn, _ action: String) throws {
        guard result == kIOReturnSuccess else {
            throw AssertionBackendError("\(action) returned \(result)")
        }
    }
}
#else
public enum IOKitPowerAssertionBackendUnavailable {
    public static let reason = "IOKit power assertions are only available on macOS"
}
#endif
