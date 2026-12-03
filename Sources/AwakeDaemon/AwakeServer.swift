import AwakeCore
import CPlatform
import Dispatch
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(os)
import os

/// launchd discards the LaunchAgent's stderr, so this is the only record of
/// daemon failures on an installed Mac.
private let daemonLogger = Logger(subsystem: "pro.willc.awake", category: "daemon")
#endif

public final class AwakeServer: @unchecked Sendable {
    public let locations: AwakeLocations
    private let engine: HoldEngine
    private let prober: WatchedFileProber
    private let processes = SystemProcessTable()
    private let peers: any PeerAuthenticating
    private let launchAgentController: any LaunchAgentController
    private let menuLauncher: any MenuBarLaunching
    private let executablePath: String
    #if os(macOS)
    private let pidWatch = DispatchPidWatch()
    #endif
    private var listenFD: Int32 = -1
    private var wakeRead: Int32 = -1
    private var wakeWrite: Int32 = -1
    private let stopLock = NSLock()
    private var stop = false
    private let finished = DispatchSemaphore(value: 0)
    private var signalSources: [DispatchSourceSignal] = []
    private var lastTick = Date.distantPast
    #if os(macOS)
    private let macWatch = MacActivityWatch()
    #endif

    public init(
        locations: AwakeLocations,
        backend: (any PowerAssertionBackend)? = nil,
        peers: (any PeerAuthenticating)? = nil,
        launchAgent: (any LaunchAgentController)? = nil,
        menuLauncher: (any MenuBarLaunching)? = nil,
        executablePath: String? = nil
    ) throws {
        self.locations = locations
        self.peers = peers ?? SystemPeerAuthenticator()
        self.launchAgentController = launchAgent ?? UnavailableLaunchAgentController()
        self.menuLauncher = menuLauncher ?? makeMenuBarLauncher()
        self.executablePath = executablePath ?? currentDaemonExecutablePath()
        if unixSocketAccepts(locations.socketPath) {
            throw AwakeFailure.usage("awake serve is already running at \(locations.socketPath)")
        }
        prober = WatchedFileProber()
        let clock = SystemClock()
        let now = clock.now()
        let store = try StateStore(directory: locations.directory)
        engine = try HoldEngine(
            backend: backend ?? makePowerBackend(),
            processes: processes,
            files: prober,
            apps: makeAppListing(),
            store: store,
            clock: clock,
            identity: DaemonIdentity(
                pid: Int32(ProcessInfo.processInfo.processIdentifier),
                version: Policy.productVersion,
                startedAt: now.wall,
                socketPath: locations.socketPath
            )
        )
    }

    public func run() throws {
        try listen()
        installTerminationSignalHandlers()
        let thread = Thread { [self] in
            self.pollUntilStopped()
            self.markStopped()
            self.finished.signal()
        }
        thread.name = "awake.serve"
        thread.start()
        #if os(macOS)
        macWatch.startObserving { [self] in self.wake() }
        if Thread.isMainThread {
            // awake-daemon: own the main run loop (DispatchQueue.main for
            // WorkspaceAppListing and the NSWorkspace observer). The port
            // keeps an otherwise-empty run loop from returning at once.
            let keepAlive = NSMachPort()
            RunLoop.main.add(keepAlive, forMode: .default)
            while !isStopped {
                _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.25))
            }
            RunLoop.main.remove(keepAlive, forMode: .default)
            _ = finished.wait(timeout: .now() + 5)
        } else {
            // awake serve runs here on a cooperative-pool thread (async
            // entry point); the runtime services DispatchQueue.main on the
            // real main thread. RunLoop.main.run() from this thread returns
            // immediately, which used to exit serve right after binding.
            finished.wait()
        }
        #else
        finished.wait()
        #endif
    }

    /// SIGINT/SIGTERM end the serve loop through requestStop() so the socket
    /// file is unlinked instead of left stale. SIGHUP is left alone: nohup
    /// starts serve with it ignored, and a plain foreground serve should
    /// still die with its terminal.
    private func installTerminationSignalHandlers() {
        for signo in [SIGINT, SIGTERM] {
            awake_ignore_signal(signo)
            let source = DispatchSource.makeSignalSource(signal: signo, queue: .global())
            source.setEventHandler { [self] in self.requestStop() }
            source.resume()
            signalSources.append(source)
        }
    }

    public func startForTests() throws {
        try listen()
        let thread = Thread { [self] in
            self.pollUntilStopped()
            self.finished.signal()
        }
        thread.start()
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: locations.socketPath) {
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    public func stopForTests() {
        requestStop()
        _ = finished.wait(timeout: .now() + 5)
    }

    private func listen() throws {
        var pipes = [Int32](repeating: 0, count: 2)
        let opened = pipes.withUnsafeMutableBufferPointer { buffer in
            pipe(buffer.baseAddress)
        }
        if opened != 0 {
            throw AwakeFailure.usage("could not open the wake pipe")
        }
        wakeRead = pipes[0]
        wakeWrite = pipes[1]
        listenFD = try bindUnixSocket(locations.socketPath)
    }

    private func pollUntilStopped() {
        while !isStopped {
            #if os(macOS)
            macWatch.sync(paths: engine.activeFilePaths(), prober: prober)
            pidWatch.sync(pids: engine.watchedProcessIDs()) { [self] in self.wake() }
            #endif
            var fds = [
                pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
                pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0),
            ]
            let polled = fds.withUnsafeMutableBufferPointer { buffer -> (Int32, Int32) in
                errno = 0
                let ready = poll(buffer.baseAddress, nfds_t(buffer.count), 200)
                return (ready, errno)
            }
            if polled.0 < 0 {
                // A stale errno here used to look like a fatal poll error and
                // tear the listen socket down, which aborts queued clients.
                if polled.1 == EINTR { continue }
                break
            }
            if fds[1].revents != 0 {
                var junk = [UInt8](repeating: 0, count: 32)
                _ = junk.withUnsafeMutableBytes { read(wakeRead, $0.baseAddress, $0.count) }
                if isStopped { break }
            }
            if fds[0].revents & Int16(POLLIN) != 0 {
                acceptOne()
            }
            if Date().timeIntervalSince(lastTick) >= 1 {
                lastTick = Date()
                do {
                    for event in try engine.tick() {
                        log("hold \(event.id.uuidString) \(event.state.rawValue) \(event.detail)")
                    }
                } catch {
                    log("tick failed: \(error)")
                }
            }
        }
        shutdownSocket()
    }

    private func acceptOne() {
        let client = accept(listenFD, nil, nil)
        if client < 0 { return }
        // One close only. The descriptor number is reused by the next
        // socket() in this process, so a second close drops that connection.
        defer { close(client) }
        setReceiveTimeout(client, seconds: 5)
        guard let peer = peers.credential(for: client) else {
            respond(client, failure: .usage("could not read peer credentials"))
            return
        }
        if !peerIsAllowed(peerUID: peer.uid, daemonUID: peers.daemonUID) {
            return
        }
        do {
            let line = try readLine(client)
            let request = try decodeRequest(line)
            let data = try handle(request, peer: peer)
            try writeAll(client, data: data + Data([10]))
        } catch let failure as AwakeFailure {
            if failure.code == "assertion_failed" {
                log("request from pid \(peer.pid) failed: \(failure.message)")
            }
            respond(client, failure: failure)
        } catch {
            respond(client, failure: .usage("malformed request"))
        }
    }

    private func handle(_ request: ClientRequest, peer: PeerCredential) throws -> Data {
        let zone = TimeZone.current
        switch request {
        case .create(let command):
            let holdsBefore = engine.status().holds.count
            let outcome = try engine.create(command, peer: peer)
            if let bundle = menuBarBundleToOpen(
                executablePath: executablePath,
                holdsBefore: holdsBefore,
                interactive: outcome.hold.interactive
            ) {
                log("opening menu bar \(bundle.path)")
                menuLauncher.openMenuBar(at: bundle)
            }
            log("hold \(outcome.hold.id.uuidString) created \(outcome.hold.owner): \(outcome.hold.reason)")
            return try encodeCreate(outcome, timeZone: zone)
        case .release(let selector):
            let ids = try engine.release(selector)
            log("released \(ids.map(\.uuidString).joined(separator: ", "))")
            return try encodeRelease(ids, timeZone: zone)
        case .heartbeat(let id):
            let hold = try engine.heartbeat(id: id)
            return try encodeHold(hold, timeZone: zone)
        case .setDisplay(let id, let enabled):
            let hold = try engine.setDisplay(id: id, enabled: enabled)
            log("hold \(hold.id.uuidString) display \(enabled)")
            return try encodeHold(hold, timeZone: zone)
        case .status:
            var document = engine.status()
            document.daemon.launchAgent = launchAgentController.currentStatus().rawValue
            return try encodeStatus(document, timeZone: zone)
        }
    }

    private func respond(_ fd: Int32, failure: AwakeFailure) {
        guard let data = try? encodeFailure(failure, timeZone: .current) else { return }
        try? writeAll(fd, data: data + Data([10]))
    }

    private func requestStop() {
        markStopped()
        wake()
    }

    /// Sets the stop flag without a wake write, for the poll thread reporting
    /// its own exit back to a main thread waiting in run().
    private func markStopped() {
        stopLock.lock()
        stop = true
        stopLock.unlock()
    }

    private var isStopped: Bool {
        stopLock.lock()
        defer { stopLock.unlock() }
        return stop
    }

    private func wake() {
        var byte: UInt8 = 1
        if wakeWrite >= 0 {
            _ = withUnsafePointer(to: &byte) { write(wakeWrite, $0, 1) }
        }
    }

    private func shutdownSocket() {
        #if os(macOS)
        pidWatch.sync(pids: []) {}
        #endif
        closeOwned(&listenFD)
        closeOwned(&wakeRead)
        closeOwned(&wakeWrite)
        _ = locations.socketPath.withCString { unlink($0) }
    }

    private func closeOwned(_ fd: inout Int32) {
        let current = fd
        fd = -1
        if current >= 0 {
            close(current)
        }
    }

    private func log(_ message: String) {
        let line = Data("awake: \(message)\n".utf8)
        FileHandle.standardError.write(line)
        #if canImport(os)
        daemonLogger.notice("\(message, privacy: .public)")
        #endif
    }
}

func makeAppListing() -> any AppListing {
    #if os(macOS)
    return WorkspaceAppListing()
    #else
    return EmptyAppListing()
    #endif
}
