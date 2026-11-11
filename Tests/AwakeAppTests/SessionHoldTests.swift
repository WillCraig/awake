import AwakeApp
import AwakeCore
import Foundation
import Testing

private let zone = TimeZone(identifier: "America/New_York")!

private func start(of day: Int = 4) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: 14, minute: 0))!
}

private func manualClock() -> ManualClock {
    ManualClock(AwakeTime(wall: start(), monotonic: 50_000, timeZone: zone))
}

private func kinds(_ backend: InMemoryPowerAssertionBackend) -> [AssertionKind] {
    backend.snapshot().map(\.kind)
}

private final class RecordingKeepAlive: SessionKeepAlive, @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (begins: 0, ends: 0)

    var begins: Int { lock.withLock { counts.begins } }
    var ends: Int { lock.withLock { counts.ends } }

    func begin(reason: String) {
        lock.withLock { counts.begins += 1 }
    }

    func end() {
        lock.withLock { counts.ends += 1 }
    }
}

private final class LogRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(SessionLogLevel, String)] = []

    var entries: [(SessionLogLevel, String)] { lock.withLock { stored } }

    var sink: SessionLog {
        { [self] level, message in lock.withLock { stored.append((level, message)) } }
    }

    func contains(_ level: SessionLogLevel, _ text: String) -> Bool {
        entries.contains { $0.0 == level && $0.1.contains(text) }
    }
}

private final class FailableBackend: PowerAssertionBackend, @unchecked Sendable {
    let inner = InMemoryPowerAssertionBackend()
    private let lock = NSLock()
    private var failing = false

    var failCreates: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    func create(kind: AssertionKind, details: String, timeout: TimeInterval?) throws -> UInt32 {
        if failCreates {
            throw AssertionBackendError("create failed")
        }
        return try inner.create(kind: kind, details: details, timeout: timeout)
    }

    func setDetails(id: UInt32, details: String) throws { try inner.setDetails(id: id, details: details) }
    func setTimeout(id: UInt32, seconds: TimeInterval) throws { try inner.setTimeout(id: id, seconds: seconds) }
    func reportedTimeout(id: UInt32) -> TimeInterval? { inner.reportedTimeout(id: id) }
    func release(id: UInt32) throws { try inner.release(id: id) }
    func isHeld(id: UInt32) -> Bool { inner.isHeld(id: id) }
    func declareUserActivity() throws { try inner.declareUserActivity() }
    func endUserActivity() throws { try inner.endUserActivity() }
}

@Test func allowingDisplaySleepTakesBothSystemSleepTypes() throws {
    let backend = InMemoryPowerAssertionBackend()
    let controller = MenuSessionController(backend: backend, clock: manualClock(), keepDisplayAwake: false)
    try controller.start(.hours(5))

    #expect(Set(kinds(backend)) == [.preventUserIdleSystemSleep, .preventSystemSleep])
    #expect(kinds(backend).count == 2)
    #expect(backend.snapshot().allSatisfy { $0.timeout == nil })
    #expect(controller.displayAssertionID == nil)
    #expect(controller.systemSleepAssertionID != nil)
    #expect(backend.userActivityCount == 0)
}

@Test func keepingTheDisplayAwakeSkipsTheStrongerSystemSleepType() throws {
    let backend = InMemoryPowerAssertionBackend()
    let controller = MenuSessionController(backend: backend, clock: manualClock(), keepDisplayAwake: true)
    try controller.start(.hours(8))

    #expect(Set(kinds(backend)) == [.preventUserIdleSystemSleep, .preventUserIdleDisplaySleep])
    #expect(controller.systemSleepAssertionID == nil)
}

@Test func togglingTheDisplaySwapsTheSystemSleepAssertion() throws {
    let backend = InMemoryPowerAssertionBackend()
    let controller = MenuSessionController(backend: backend, clock: manualClock(), keepDisplayAwake: true)
    try controller.start(.hours(5))

    try controller.setKeepDisplayAwake(false)
    #expect(Set(kinds(backend)) == [.preventUserIdleSystemSleep, .preventSystemSleep])
    try controller.setKeepDisplayAwake(true)
    #expect(Set(kinds(backend)) == [.preventUserIdleSystemSleep, .preventUserIdleDisplaySleep])
    try controller.end()
    #expect(backend.snapshot().isEmpty)
}

@Test func aDroppedAssertionIsRecreatedOnTheNextTick() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = manualClock()
    let logs = LogRecorder()
    let controller = MenuSessionController(
        backend: backend,
        clock: manual,
        keepDisplayAwake: false,
        log: logs.sink
    )
    try controller.start(.hours(5))
    let system = try #require(controller.systemAssertionID)
    let systemSleep = try #require(controller.systemSleepAssertionID)

    backend.drop(id: systemSleep)
    manual.advance(1)
    #expect(try controller.tick(appRunning: true, file: nil) == nil)
    let replacement = try #require(controller.systemSleepAssertionID)
    #expect(replacement != systemSleep)
    #expect(backend.isHeld(id: replacement))
    #expect(controller.systemAssertionID == system)
    #expect(kinds(backend).count == 2)
    #expect(backend.snapshot().allSatisfy { $0.timeout == nil && $0.details.contains("menu:") })
    #expect(logs.contains(.error, "dropped"))
    #expect(logs.contains(.info, "recreated"))

    backend.drop(id: system)
    backend.drop(id: replacement)
    manual.advance(1)
    #expect(try controller.tick(appRunning: true, file: nil) == nil)
    #expect(Set(kinds(backend)) == [.preventUserIdleSystemSleep, .preventSystemSleep])
    #expect(controller.session != nil)
}

@Test func aDroppedDisplayAssertionIsRecreated() throws {
    let backend = InMemoryPowerAssertionBackend()
    let controller = MenuSessionController(backend: backend, clock: manualClock(), keepDisplayAwake: true)
    try controller.start(.indefinite)
    let display = try #require(controller.displayAssertionID)

    backend.drop(id: display)
    #expect(try controller.tick(appRunning: true, file: nil) == nil)
    let replacement = try #require(controller.displayAssertionID)
    #expect(backend.isHeld(id: replacement))
    #expect(controller.session?.display == true)
}

@Test func aFailedRecreateIsThrownAndRetriedWithoutEndingTheSession() throws {
    let backend = FailableBackend()
    let manual = manualClock()
    let logs = LogRecorder()
    let controller = MenuSessionController(
        backend: backend,
        clock: manual,
        keepDisplayAwake: false,
        log: logs.sink
    )
    try controller.start(.hours(5))
    let systemSleep = try #require(controller.systemSleepAssertionID)
    backend.inner.drop(id: systemSleep)

    backend.failCreates = true
    #expect(throws: AwakeFailure.self) {
        try controller.tick(appRunning: true, file: nil)
    }
    #expect(controller.session != nil)
    #expect(controller.systemSleepAssertionID == nil)
    #expect(logs.contains(.error, "could not recreate"))

    backend.failCreates = false
    #expect(try controller.tick(appRunning: true, file: nil) == nil)
    #expect(controller.systemSleepAssertionID != nil)
    #expect(backend.inner.snapshot().count == 2)
}

@Test func theSessionEndsAtTheMonotonicDeadline() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = manualClock()
    let keepAlive = RecordingKeepAlive()
    let controller = MenuSessionController(
        backend: backend,
        clock: manual,
        keepDisplayAwake: false,
        keepAlive: keepAlive
    )
    try controller.start(.hours(5))

    manual.advance(5 * 3600 - 1)
    #expect(try controller.tick(appRunning: true, file: nil) == nil)
    #expect(controller.session != nil)
    #expect(backend.snapshot().count == 2)
    #expect(keepAlive.ends == 0)

    manual.advance(1)
    #expect(try controller.tick(appRunning: true, file: nil) == .expired)
    #expect(controller.session == nil)
    #expect(backend.snapshot().isEmpty)
    #expect(keepAlive.begins == 1)
    #expect(keepAlive.ends == 1)
}

@Test func aWallClockJumpForwardDoesNotEndTheSessionEarly() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = manualClock()
    let controller = MenuSessionController(backend: backend, clock: manual, keepDisplayAwake: false)
    try controller.start(.hours(8))

    manual.advance(60)
    manual.setWall(manual.time.wall.addingTimeInterval(24 * 3600))
    #expect(try controller.tick(appRunning: true, file: nil) == nil)
    #expect(controller.session != nil)
    #expect(backend.snapshot().count == 2)

    let remaining = try #require(controller.session?.endsAt).timeIntervalSince(manual.time.wall)
    #expect(abs(remaining - (8 * 3600 - 60)) < 1)

    manual.time.monotonic += 8 * 3600 - 60
    #expect(try controller.tick(appRunning: true, file: nil) == .expired)
}

@Test func aWallClockJumpBackDoesNotExtendTheSession() throws {
    let backend = InMemoryPowerAssertionBackend()
    let manual = manualClock()
    let controller = MenuSessionController(backend: backend, clock: manual, keepDisplayAwake: true)
    try controller.start(.hours(5))

    manual.setWall(manual.time.wall.addingTimeInterval(-10 * 3600))
    manual.time.monotonic += 5 * 3600
    #expect(try controller.tick(appRunning: true, file: nil) == .expired)
    #expect(backend.snapshot().isEmpty)
}

@Test func theProcessStaysAliveForTheWholeSession() throws {
    let backend = InMemoryPowerAssertionBackend()
    let keepAlive = RecordingKeepAlive()
    let controller = MenuSessionController(
        backend: backend,
        clock: manualClock(),
        keepDisplayAwake: false,
        keepAlive: keepAlive
    )
    try controller.start(.hours(5))
    try controller.start(.hours(8))
    #expect(keepAlive.begins == 2)
    #expect(keepAlive.ends == 0)
    try controller.end()
    #expect(keepAlive.ends == 1)
    try controller.end()
    #expect(keepAlive.ends == 1)
}

@Test func aFailedStartNeverStartsTheKeepAlive() throws {
    let backend = FailableBackend()
    backend.failCreates = true
    let keepAlive = RecordingKeepAlive()
    let controller = MenuSessionController(
        backend: backend,
        clock: manualClock(),
        keepDisplayAwake: false,
        keepAlive: keepAlive
    )
    #expect(throws: AwakeFailure.self) {
        try controller.start(.hours(5))
    }
    #expect(keepAlive.begins == 0)
    #expect(keepAlive.ends == 0)
}
