import AppKit
import ApplicationServices

struct PersonalField {
    let element: AXUIElement
    let pid: pid_t
    let text: String
    let selection: NSRange
    let webField: Bool

    static func snapshot(pid: pid_t) -> Self? {
        guard !AXText.isSecureInputActive() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let field = AXText.element(app, kAXFocusedUIElementAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(field, 0.12)
        guard let metadata = AXText.editableTextLabel(field), !AXText.isComposing(field),
              !AXText.isTerminalField(field),
              AXText.attribute(field, "AXProtectedContent") as Bool? != true else { return nil }
        let label = (metadata ?? "").lowercased()
        let markers = ["password", "passcode", "passphrase", "credential", "verification code",
                       "one-time", "security code", "credit card", "card number", "api key",
                       "secret key", "address and search", "address bar", "url bar", "location bar",
                       "security answer", "recovery code", "username", "login", "sign in", "otp", "token"]
        guard !markers.contains(where: label.contains), !AXText.isSecureInputActive(),
              let range = selectedRange(field),
              let text: String = AXText.attribute(field, kAXValueAttribute),
              !AXText.looksMasked(text) else { return nil }
        let length = text.utf16.count
        guard length <= 250_000, range.location <= length,
              range.length <= length - range.location, Range(range, in: text) != nil else { return nil }
        return Self(element: field, pid: pid, text: text, selection: range,
                    webField: isWebField(field, app: app))
    }

    private static func isWebField(_ element: AXUIElement, app: AXUIElement) -> Bool {
        if let _: String = AXText.attribute(element, "AXDOMIdentifier") { return true }
        let bundle = AXText.calls.bundleID(app)?.lowercased() ?? ""
        return ["chrome", "chromium", "safari", "firefox", "brave", "edge", "arc", "slack", "electron", "discord"]
            .contains { bundle.split(separator: ".").contains(Substring($0)) }
    }

    static func selectedRange(_ field: AXUIElement) -> NSRange? {
        guard let value: AXValue = AXText.attribute(field, kAXSelectedTextRangeAttribute),
              AXValueGetType(value) == .cfRange else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    static func setSelection(_ selection: NSRange, in field: AXUIElement) -> Bool {
        var range = CFRange(location: selection.location, length: selection.length)
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    func matches(_ other: Self) -> Bool {
        pid == other.pid && element == other.element && selection == other.selection && text == other.text
    }

    func proofreadingRange() -> NSRange? {
        guard !text.isEmpty else { return nil }
        if selection.length > 0 { return selection.length <= 1800 ? selection : nil }
        let ns = text as NSString
        let paragraph = ns.paragraphRange(for: selection)
        var length = paragraph.length
        while length > 0, [10, 13, 0x2029, 0x2028].contains(ns.character(at: paragraph.location + length - 1)) {
            length -= 1
        }
        return (1...1800).contains(length) ? NSRange(location: paragraph.location, length: length) : nil
    }

    func replacing(_ range: NSRange, with replacement: String, caret: Int,
                   isCurrent: () -> Bool) -> PersonalField? {
        guard isCurrent(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let live = Self.snapshot(pid: pid), matches(live),
              isCurrent(), !AXText.isSecureInputActive(),
              let _ = Range(range, in: text) else { return nil }
        if !webField {
            var settable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
                  settable.boolValue else { return nil }
        }
        let changedSelection = range != selection
        if changedSelection && !Self.setSelection(range, in: element) { return nil }
        // Chromium and some WebKit fields expose AXSelectedText as settable
        // without honoring the write. Give their editor real input over the
        // verified selection so input handlers and native undo can see it.
        if webField && changedSelection { Thread.sleep(forTimeInterval: 0.012) }
        guard isCurrent(), !AXText.isSecureInputActive(),
              let confirmed = Self.snapshot(pid: pid), confirmed.element == element,
              confirmed.selection == range, confirmed.text == text,
              isCurrent(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              !AXText.isSecureInputActive() else {
            if changedSelection, Self.selectedRange(element) == range,
               (AXText.attribute(element, kAXValueAttribute) as String?) == text {
                _ = Self.setSelection(selection, in: element)
            }
            return nil
        }
        if webField {
            if replacement.isEmpty {
                TextInjector.press(KeyCode.delete, times: 1, to: pid)
            } else {
                TextInjector.insert(replacement, to: pid)
            }
            Thread.sleep(forTimeInterval: 0.025)
        } else if AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, replacement as CFString) != .success {
            if changedSelection, Self.selectedRange(element) == range { _ = Self.setSelection(selection, in: element) }
            return nil
        }
        let expected = (text as NSString).replacingCharacters(in: range, with: replacement)
        let finalSelection = NSRange(location: caret, length: 0)
        if isCurrent(), (AXText.attribute(element, kAXValueAttribute) as String?) == expected,
           Self.selectedRange(element) != finalSelection {
            _ = Self.setSelection(finalSelection, in: element)
        }
        guard let after = Self.snapshot(pid: pid), after.element == element, after.text == expected else { return nil }
        return after
    }
}
