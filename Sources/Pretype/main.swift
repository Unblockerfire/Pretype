import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = PersonalApp()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
