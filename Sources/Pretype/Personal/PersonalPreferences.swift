import AppKit
import Observation

enum ProofShortcut: String, CaseIterable {
    case optionA = "⌥A"
    case optionShiftA = "⌥⇧A"
    case controlOptionA = "⌃⌥A"
    case optionShiftP = "⌥⇧P"
    case off = "Off"

    func matches(key: Int64, modifiers: CGEventFlags) -> Bool {
        switch self {
        case .optionA: return key == 0 && modifiers == [.maskAlternate]
        case .optionShiftA: return key == 0 && modifiers == [.maskAlternate, .maskShift]
        case .controlOptionA: return key == 0 && modifiers == [.maskControl, .maskAlternate]
        case .optionShiftP: return key == 35 && modifiers == [.maskAlternate, .maskShift]
        case .off: return false
        }
    }
}

@MainActor @Observable
final class PersonalPreferences {
    var enabled = UserDefaults.standard.object(forKey: "personal.autocorrect") as? Bool ?? true {
        didSet { save(enabled, "autocorrect") }
    }
    var strength = CorrectionStrength(rawValue: UserDefaults.standard.string(forKey: "personal.strength") ?? "") ?? .aggressive {
        didSet { save(strength.rawValue, "strength") }
    }
    var shortcut = ProofShortcut(rawValue: UserDefaults.standard.string(forKey: "personal.shortcut") ?? "") ?? .optionA {
        didSet { save(shortcut.rawValue, "shortcut") }
    }
    var autocomplete = UserDefaults.standard.bool(forKey: "personal.autocomplete") {
        didSet { save(autocomplete, "autocomplete") }
    }
    var kept = Set(UserDefaults.standard.stringArray(forKey: "personal.dictionary") ?? []) {
        didSet { save(kept.sorted(), "dictionary") }
    }
    var excluded = UserDefaults.standard.stringArray(forKey: "personal.excludedApps") ?? [] {
        didSet { save(excluded, "excludedApps") }
    }
    var typingSource = PersonalSource(rawValue: UserDefaults.standard.string(forKey: "personal.typingSource") ?? "") ?? .off {
        didSet { save(typingSource.rawValue, "typingSource") }
    }
    var proofSource = PersonalSource(rawValue: UserDefaults.standard.string(forKey: "personal.proofSource") ?? "") ?? .off {
        didSet { save(proofSource.rawValue, "proofSource") }
    }
    var typingLocal = UserDefaults.standard.string(forKey: "personal.typingLocal") ?? "" {
        didSet { save(typingLocal, "typingLocal") }
    }
    var proofLocal = UserDefaults.standard.string(forKey: "personal.proofLocal") ?? "" {
        didSet { save(proofLocal, "proofLocal") }
    }
    var cloudEnabled = UserDefaults.standard.bool(forKey: "personal.cloudEnabled") {
        didSet { save(cloudEnabled, "cloudEnabled") }
    }
    var provider = UserDefaults.standard.string(forKey: "personal.provider") ?? "custom" {
        didSet { save(provider, "provider") }
    }
    var endpoint = UserDefaults.standard.string(forKey: "personal.endpoint") ?? "" {
        didSet { save(endpoint, "endpoint") }
    }
    var typingModel = UserDefaults.standard.string(forKey: "personal.typingModel") ?? "" {
        didSet { save(typingModel, "typingModel") }
    }
    var proofModel = UserDefaults.standard.string(forKey: "personal.proofModel") ?? "" {
        didSet { save(proofModel, "proofModel") }
    }
    var changed: (() -> Void)?

    var keychainAccount: String { "personal.\(provider)" }

    func source(_ role: PersonalRole) -> PersonalSource {
        let source = role == .typing ? typingSource : proofSource
        if source == .cloud && !cloudEnabled { return .off }
        return source
    }

    func cloudConfig(_ role: PersonalRole) -> APIConfig {
        var config = APIConfig(provider: .named(provider), kind: .text, enabled: cloudEnabled)
        config.baseURL = endpoint
        config.model = role == .typing ? typingModel : proofModel
        return config
    }

    func keep(_ word: String) {
        let value = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard PersonalSpelling.isWord(value) else { return }
        kept.insert(value)
    }

    func excludes(_ id: String) -> Bool {
        id == Bundle.main.bundleIdentifier || excluded.contains { id.caseInsensitiveCompare($0) == .orderedSame }
            || AppPolicy.isCredentialApp(id) || AppPolicy.isTerminal(id) || AppPolicy.isCodeEditor(id)
    }

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: "personal." + key)
        changed?()
    }
}
