#if canImport(IOKit)
@testable import AwakeAssertions
import Testing

@Test func iokitEndUserActivityReleasesALiveID() throws {
    let backend = IOKitPowerAssertionBackend()
    try backend.declareUserActivity()
    let id = try #require(backend.cachedUserActivityID)
    #expect(backend.isHeld(id: id))
    try backend.endUserActivity()
    #expect(backend.cachedUserActivityID == nil)
    #expect(!backend.isHeld(id: id))
}

/// powerd's timeout releases the one-shot and leaves the cached ID.
/// `IOPMAssertionRelease` on that ID is `kIOReturnBadArgument` (`0xe00002c2`).
@Test func iokitEndUserActivityForgetsAnIDPowerdAlreadyReleased() throws {
    let backend = IOKitPowerAssertionBackend()
    defer { try? backend.endUserActivity() }
    try backend.declareUserActivity()
    let stale = try #require(backend.cachedUserActivityID)
    backend.releaseCachedUserActivityWithoutForgetting()
    #expect(backend.cachedUserActivityID == stale)
    #expect(!backend.isHeld(id: stale))
    try backend.endUserActivity()
    #expect(backend.cachedUserActivityID == nil)
}

@Test func iokitDeclareUserActivityReplacesAnIDPowerdAlreadyReleased() throws {
    let backend = IOKitPowerAssertionBackend()
    defer { try? backend.endUserActivity() }
    try backend.declareUserActivity()
    let stale = try #require(backend.cachedUserActivityID)
    backend.releaseCachedUserActivityWithoutForgetting()
    try backend.declareUserActivity()
    let refreshed = try #require(backend.cachedUserActivityID)
    #expect(refreshed != stale)
    #expect(backend.isHeld(id: refreshed))
    try backend.endUserActivity()
    #expect(backend.cachedUserActivityID == nil)
    #expect(!backend.isHeld(id: refreshed))
}

#endif
