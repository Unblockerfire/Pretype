import AppKit
import SwiftUI

@MainActor
final class PersonalApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let typing = PersonalTyping()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item.button?.image = NSImage(systemSymbolName: "checkmark.bubble", accessibilityDescription: "Pretype Personal")
        item.button?.toolTip = "Pretype Personal"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        installMainMenu()
        typing.tap.keepUp()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { typing.stop() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if !typing.tap.isActive {
            add("Grant Accessibility…", #selector(grant), to: menu)
        }
        if !typing.status.isEmpty {
            let status = menu.addItem(withTitle: typing.status, action: nil, keyEquivalent: "")
            status.isEnabled = false
        }
        add("Proofread", #selector(proofread), to: menu)
        let toggle = add("Autocorrect", #selector(toggle), to: menu)
        toggle.state = typing.preferences.enabled ? .on : .off
        if let word = typing.lastWordToKeep {
            add("Remember “\(word)”", #selector(remember), to: menu)
        }
        menu.addItem(.separator())
        add("Settings…", #selector(openSettings), key: ",", to: menu)
        add("Quit Pretype Personal", #selector(quit), key: "q", to: menu)
    }

    @discardableResult private func add(_ title: String, _ action: Selector, key: String = "", to menu: NSMenu) -> NSMenuItem {
        let menuItem = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        menuItem.target = self
        return menuItem
    }

    @objc private func proofread() { typing.startProofreading() }
    @objc private func grant() { Permissions.openSettings() }
    @objc private func toggle() { typing.preferences.enabled.toggle() }
    @objc private func remember() { typing.rememberLast() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func openSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
                                  backing: .buffered, defer: false)
            window.title = "Pretype Personal Settings"
            window.contentViewController = NSHostingController(rootView: PersonalSettingsView(
                typing: typing, preferences: typing.preferences, models: typing.inference))
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { NSApp.setActivationPolicy(.accessory) }

    private func installMainMenu() {
        let main = NSMenu()
        let application = NSMenu(title: "Pretype Personal")
        add("Settings…", #selector(openSettings), key: ",", to: application)
        add("Close Settings", #selector(closeSettings), key: "w", to: application)
        add("Quit Pretype Personal", #selector(quit), key: "q", to: application)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        for menu in [application, edit] {
            main.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu
        }
        NSApp.mainMenu = main
    }

    @objc private func closeSettings() { settingsWindow?.close() }
}
