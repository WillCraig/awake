import Foundation

#if os(macOS)
import AppKit
import AwakeCore
import Darwin
import Dispatch

final class WorkspaceAppListing: AppListing {
    func runningApplications() -> [ListedApp] {
        let read = {
            NSWorkspace.shared.runningApplications.map {
                ListedApp(bundleIdentifier: $0.bundleIdentifier, localizedName: $0.localizedName ?? "")
            }
        }
        if Thread.isMainThread {
            return read()
        }
        return DispatchQueue.main.sync(execute: read)
    }

    func systemKnowsBundleIdentifier(_ bundleIdentifier: String) -> Bool {
        let read = {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil
        }
        if Thread.isMainThread {
            return read()
        }
        return DispatchQueue.main.sync(execute: read)
    }
}

/// Vnode watch for a file that exists, or for its parent while the file is
/// still missing. The 1-second serve tick is the backup stat poll.
final class MacActivityWatch {
    private var sources: [String: VnodeWatch] = [:]
    private var watching: [String: String] = [:]

    func sync(paths: [String], prober: WatchedFileProber) {
        let wanted = Set(paths)
        for key in sources.keys where !wanted.contains(key) {
            sources[key]?.cancel()
            sources[key] = nil
            watching[key] = nil
        }
        for path in paths {
            let lexical = FileManager.default.fileExists(atPath: path)
                ? path
                : URL(fileURLWithPath: path).deletingLastPathComponent().path
            let target = canonicalPath(lexical) ?? lexical
            if watching[path] == target, sources[path] != nil {
                continue
            }
            sources[path]?.cancel()
            sources[path] = VnodeWatch(path: target) { [weak prober] in
                prober?.noteEvent(path: path)
            }
            watching[path] = target
        }
    }

    func startObserving(nudge: @escaping () -> Void) {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { _ in
            nudge()
        }
    }
}

final class DispatchPidWatch {
    private var sources: [Int32: DispatchSourceProcess] = [:]

    func sync(pids: [Int32], onExit: @escaping () -> Void) {
        let wanted = Set(pids)
        for pid in sources.keys where !wanted.contains(pid) {
            sources[pid]?.cancel()
            sources[pid] = nil
        }
        for pid in pids where pid > 1 && sources[pid] == nil {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
            source.setEventHandler {
                onExit()
            }
            source.resume()
            sources[pid] = source
        }
    }
}

private final class VnodeWatch {
    private let fd: Int32
    private let source: DispatchSourceFileSystemObject

    init?(path: String, onEvent: @escaping () -> Void) {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        self.fd = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .attrib, .rename, .delete, .link, .revoke],
            queue: .global()
        )
        source.setEventHandler(handler: onEvent)
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    func cancel() {
        source.cancel()
    }
}
#else
enum MacActivityWatchPlaceholder {}
#endif
