import Foundation
#if os(macOS)
import AppKit
import Darwin
import MachO
import os
#endif

/// Opens the menu bar app when a non-interactive hold becomes the first one.
/// Not a login item: the daemon only launches the app bundle that is already
/// on disk. `awake install` remains the only registration path.
public protocol MenuBarLaunching: Sendable {
    func openMenuBar(at bundleURL: URL)
}

public struct IdleMenuBarLauncher: MenuBarLaunching {
    public init() {}

    public func openMenuBar(at bundleURL: URL) {}
}

/// The bundle that contains `executablePath`, when that path is
/// `Something.app/Contents/MacOS/<tool>`. A `swift build` product is not
/// inside an app bundle, so this returns nil and the daemon leaves the menu
/// alone.
public func appBundleContaining(executablePath: String) -> URL? {
    let trimmed = executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let executable = URL(fileURLWithPath: trimmed).standardizedFileURL
    let macOSDirectory = executable.deletingLastPathComponent()
    guard macOSDirectory.lastPathComponent == "MacOS" else { return nil }
    let contents = macOSDirectory.deletingLastPathComponent()
    guard contents.lastPathComponent == "Contents" else { return nil }
    let bundle = contents.deletingLastPathComponent()
    guard bundle.pathExtension == "app" else { return nil }
    return bundle
}

/// Bundle to open when `holdsBefore` is the daemon's hold count before this
/// create. A later hold does not open the menu again. An interactive hold is
/// the menu's own session shape and does not open a second copy.
public func menuBarBundleToOpen(executablePath: String, holdsBefore: Int, interactive: Bool) -> URL? {
    guard holdsBefore == 0, !interactive else { return nil }
    return appBundleContaining(executablePath: executablePath)
}

func currentDaemonExecutablePath() -> String {
    #if os(macOS)
    var size = UInt32(4096)
    var buffer = [CChar](repeating: 0, count: Int(size))
    if _NSGetExecutablePath(&buffer, &size) == 0 {
        return String(cString: buffer)
    }
    #else
    if let resolved = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe"), !resolved.isEmpty {
        return resolved
    }
    #endif
    return CommandLine.arguments.first ?? ""
}

func makeMenuBarLauncher() -> any MenuBarLaunching {
    #if os(macOS)
    return WorkspaceMenuBarLauncher()
    #else
    return IdleMenuBarLauncher()
    #endif
}

#if os(macOS)
private let menuLaunchLogger = Logger(subsystem: "pro.willc.awake", category: "menu-launch")

/// Opens the app bundle. `CFBundleExecutable` is `AwakeMenuBar`, so this
/// brings up the status item.
public struct WorkspaceMenuBarLauncher: MenuBarLaunching {
    public init() {}

    public func openMenuBar(at bundleURL: URL) {
        let open = {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.addsToRecentItems = false
            NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { application, error in
                guard application == nil, let error else { return }
                menuLaunchLogger.error("could not open AwakeMenuBar: \(error.localizedDescription, privacy: .public)")
            }
        }
        if Thread.isMainThread {
            open()
        } else {
            DispatchQueue.main.async(execute: open)
        }
    }
}
#endif
