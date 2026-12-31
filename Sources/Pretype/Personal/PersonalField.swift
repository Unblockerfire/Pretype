import AppKit
import ApplicationServices

/// Some Chromium contenteditables include block separators in AXValue but omit
/// them from AXSelectedTextRange and AXStringForRange. Translate only after
/// confirming the full range in the editor's own coordinate system.
struct PersonalFieldOffsets {
    let omittedBreaks: [Int]

    init(omittedBreaks: [Int] = []) { self.omittedBreaks = omittedBreaks }

    init(blockText: String) {
        omittedBreaks = blockText.utf16.enumerated().compactMap { $0.element == 10 ? $0.offset : nil }
    }

    func axRange(_ range: NSRange) -> NSRange {
        let lower = range.location - omittedBreaks.prefix { $0 < range.location }.count
        let upper = NSMaxRange(range) - omittedBreaks.prefix { $0 < NSMaxRange(range) }.count
        return NSRange(location: lower, length: upper - lower)
    }

    func textRange(_ range: NSRange) -> NSRange {
        func position(_ offset: Int, startsRange: Bool) -> Int {
            var result = offset
            for lineBreak in omittedBreaks {
                if lineBreak < result || (lineBreak == result && startsRange) { result += 1 }
                else { break }
            }
            return result
        }
        let lower = position(range.location, startsRange: true)
        let upper = range.length == 0 ? lower : position(NSMaxRange(range), startsRange: false)
        return NSRange(location: lower, length: max(0, upper - lower))
    }

    func axString(_ text: String) -> String {
        omittedBreaks.isEmpty ? text : text.replacingOccurrences(of: "\n", with: "")
    }
}

struct PersonalField {
    enum Problem: LocalizedError {
        case permission, secure, composition, field, range, selection, changed, replacement

        var errorDescription: String? {
            switch self {
            case .permission: return "Allow Pretype Personal in macOS Accessibility settings."
            case .secure: return "Proofreading is off in secure and credential fields."
            case .composition: return "Finish composing text with your input method first."
            case .field: return "Click an editable text field and try again."
            case .range: return "This editor didn’t provide a reliable selection or caret position."
            case .selection: return "This editor wouldn’t select the exact passage."
            case .changed: return "The text, selection, or active app changed. Try again."
            case .replacement: return "This editor didn’t accept the replacement."
            }
        }
    }

    let element: AXUIElement
    let pid: pid_t
    let text: String
    let selection: NSRange
    let webField: Bool
    private let offsets: PersonalFieldOffsets

    static func snapshot(pid: pid_t) -> Self? { try? capture(pid: pid) }

    static func capture(pid: pid_t, wakeEditor: Bool = false) throws -> Self {
        guard !AXText.isSecureInputActive() else { throw Problem.secure }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)

        if wakeEditor {
            // Request the renderer tree on explicit proofreading. Chromium and
            // Electron can omit the focused editor until this flag is set.
            _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        guard let field = AXText.element(app, kAXFocusedUIElementAttribute) else {
            throw Permissions.isTrusted ? Problem.field : Problem.permission
        }
        AXUIElementSetMessagingTimeout(field, 0.12)

        let subrole: String? = AXText.attribute(field, kAXSubroleAttribute)
        let markers = ["password", "passcode", "passphrase", "credential", "verification code",
                       "one-time", "security code", "credit card", "card number", "api key",
                       "secret key", "address and search", "address bar", "url bar", "location bar",
                       "security answer", "recovery code", "username", "login", "sign in", "otp", "token"]
        let labels: [String] = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute]
            .compactMap { AXText.attribute(field, $0) as String? }
        guard subrole != "AXSecureTextField", AXText.attribute(field, "AXProtectedContent") as Bool? != true,
              !labels.contains(where: { label in markers.contains(where: label.lowercased().contains) })
        else { throw Problem.secure }
        let role: String? = AXText.attribute(field, kAXRoleAttribute)
        guard ["AXTextField", "AXTextArea", "AXComboBox"].contains(role ?? ""),
              !AXText.isTerminalField(field) else { throw Problem.field }
        guard !AXText.isComposing(field) else { throw Problem.composition }
        guard !AXText.isSecureInputActive() else { throw Problem.secure }

        guard let rawSelection = selectedRange(field) else { throw Problem.range }
        guard let text: String = AXText.attribute(field, kAXValueAttribute) else { throw Problem.field }
        guard !AXText.looksMasked(text) else { throw Problem.secure }
        let length = text.utf16.count
        guard length <= 250_000 else { throw Problem.range }
        let webField = isWebField(field, app: app)
        var offsets = PersonalFieldOffsets()
        if webField && text.contains("\n") {
            let flattened = PersonalFieldOffsets(blockText: text)
            let full = NSRange(location: 0, length: length)
            // A real textarea includes editable line breaks. A block editor's
            // range string can concatenate blocks instead.
            if string(for: full, in: field) != text,
               string(for: flattened.axRange(full), in: field) == flattened.axString(text) {
                offsets = flattened
            }
        }
        let selection = offsets.textRange(rawSelection)
        guard selection.location <= length, selection.length <= length - selection.location,
              Range(selection, in: text) != nil else { throw Problem.range }
        if selection.length > 0, webField {
            let expected = offsets.axString((text as NSString).substring(with: selection))
            guard (AXText.attribute(field, kAXSelectedTextAttribute) as String?) == expected else { throw Problem.range }
        }
        return Self(element: field, pid: pid, text: text, selection: selection, webField: webField, offsets: offsets)
    }

    private static func isWebField(_ element: AXUIElement, app: AXUIElement) -> Bool {
        if let _: String = AXText.attribute(element, "AXDOMIdentifier") { return true }
        let bundle = AXText.calls.bundleID(app)?.lowercased() ?? ""
        return ["chrome", "chromium", "safari", "firefox", "brave", "edge", "arc", "slack", "electron",
                "discord", "codex", "chatgpt"]
            .contains { bundle.split(separator: ".").contains(Substring($0)) }
    }

    private static func rangeValue(_ range: NSRange) -> AXValue? {
        var raw = CFRange(location: range.location, length: range.length)
        return AXValueCreate(.cfRange, &raw)
    }

    private static func string(for range: NSRange, in element: AXUIElement) -> String? {
        guard let value = rangeValue(range) else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         value, &result) == .success else { return nil }
        return result as? String
    }

    private static func selectedRange(_ field: AXUIElement) -> NSRange? {
        guard let value: AXValue = AXText.attribute(field, kAXSelectedTextRangeAttribute),
              AXValueGetType(value) == .cfRange else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private func setSelection(_ selection: NSRange) -> Bool {
        guard let value = Self.rangeValue(offsets.axRange(selection)) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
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
                   isCurrent: () -> Bool) throws -> PersonalField {
        func isFocused() -> Bool {
            isCurrent() && !AXText.isSecureInputActive()
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
        guard isFocused(), let live = Self.snapshot(pid: pid), matches(live), isFocused(),
              Range(range, in: text) != nil else { throw Problem.changed }

        if !webField {
            var settable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
                  settable.boolValue else { throw Problem.replacement }
        }
        let rawRange = offsets.axRange(range)
        let original = (text as NSString).substring(with: range)
        let changedSelection = range != selection
        if changedSelection && !setSelection(range) { throw Problem.selection }

        func confirmedSelection() -> Bool {
            guard isFocused(), let current = Self.snapshot(pid: pid), current.element == element,
                  current.text == text, Self.selectedRange(element) == rawRange else { return false }
            if webField, range.length > 0 {
                return (AXText.attribute(element, kAXSelectedTextAttribute) as String?) == offsets.axString(original)
            }
            return true
        }
        if webField && changedSelection { Thread.sleep(forTimeInterval: 0.015) }
        guard confirmedSelection(), isFocused() else {
            if changedSelection, isFocused(), let current = Self.snapshot(pid: pid),
               current.element == element, current.text == text, Self.selectedRange(element) == rawRange {
                _ = setSelection(selection)
            }
            throw isFocused() ? Problem.selection : Problem.changed
        }

        if webField {
            // Browser AXSelectedText can claim success without editing. Use
            // real input over the checked selection, targeted to this PID.
            if replacement.isEmpty { TextInjector.press(KeyCode.delete, times: 1, to: pid) }
            else { TextInjector.insert(replacement, to: pid) }
        } else if AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, replacement as CFString) != .success {
            if changedSelection, isFocused(), Self.selectedRange(element) == rawRange { _ = setSelection(selection) }
            throw Problem.replacement
        }

        let expected = (text as NSString).replacingCharacters(in: range, with: replacement)
        let finalSelection = NSRange(location: caret, length: 0)
        for attempt in 0..<(webField ? 6 : 1) {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.025) }
            guard isFocused() else { throw Problem.changed }
            guard let after = Self.snapshot(pid: pid), after.element == element, after.text == expected else { continue }
            if after.selection != finalSelection, isFocused() { _ = after.setSelection(finalSelection) }
            return Self.snapshot(pid: pid).flatMap { $0.element == element && $0.text == expected ? $0 : nil } ?? after
        }
        throw Problem.replacement
    }
}
