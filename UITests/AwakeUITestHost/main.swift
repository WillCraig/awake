import AppKit

final class HostAppDelegate: NSObject, NSApplicationDelegate {}

let app = NSApplication.shared
let delegate = HostAppDelegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
