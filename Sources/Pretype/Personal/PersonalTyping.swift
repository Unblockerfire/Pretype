import AppKit
import Observation

@MainActor @Observable
final class PersonalTyping {
    let preferences = PersonalPreferences()
    let inference = PersonalInference()
    private(set) var status = ""
    let tap = KeyTap()

    private let dictionary = PersonalSpelling.Dictionary()
    private let ax = DispatchQueue(label: "app.pretype.personal.accessibility", qos: .userInitiated)
    private let epoch = LockedValue(0)
    private var keys = PersonalBoundaries()
    private var lastKeyAt = ContinuousClock.now
    private var boundaryTask: Task<Void, Never>?
    private var automaticTask: Task<Void, Never>?
    private var proofTask: Task<Void, Never>?
    private var completionTask: Task<Void, Never>?
    private var activation: NSObjectProtocol?
    private var overlay: SuggestionWindow?
    private var suggestion: (PersonalField, String)?
    private var inferred: [String: String] = [:]
    private var lastCorrection: (word: String, date: Date)?

    private struct Undo {
        let field: PersonalField
        let range: NSRange
        let original: String
        let word: String?
        let epoch: Int
        let date: Date
    }
    private var undo: Undo?

    init() {
        preferences.changed = { [weak self] in
            guard let self else { return }
            self.invalidate()
            self.inferred.removeAll()
            if self.preferences.source(.typing) != .local && self.preferences.source(.proof) != .local {
                self.inference.release()
            }
        }
        tap.handler = { [weak self] in self?.keyDown($0) ?? false }
        tap.mouseDownHandler = { [weak self] in self?.invalidate() }
        tap.reenabledHandler = { [weak self] in self?.invalidate() }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                       object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidate() }
        }
    }

    var lastWordToKeep: String? {
        guard let lastCorrection, Date().timeIntervalSince(lastCorrection.date) < 90 else { return nil }
        return lastCorrection.word
    }

    func rememberLast() {
        if let word = lastWordToKeep {
            preferences.keep(word)
            status = "Added \(word) to the personal dictionary."
        }
    }

    func stop() {
        invalidate()
        tap.stop()
        inference.cancelDownload()
        inference.release()
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
    }

    private func advance() -> Int { epoch.mutate { $0 += 1; return $0 } }

    private func invalidate() {
        _ = advance()
        keys = PersonalBoundaries()
        boundaryTask?.cancel()
        boundaryTask = nil
        automaticTask?.cancel()
        proofTask?.cancel()
        proofTask = nil
        if status == "Proofreading…" { status = "" }
        hideCompletion()
        undo = nil
    }

    private func hideCompletion() {
        completionTask?.cancel()
        suggestion = nil
        overlay?.hide()
    }

    private func currentApp() -> NSRunningApplication? {
        guard !AXText.isSecureInputActive(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let id = app.bundleIdentifier, !preferences.excludes(id) else { return nil }
        return app
    }

    private func keyDown(_ event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.eventSourceUserData) != TextInjector.magicTag else { return false }
        guard let app = currentApp() else {
            if keys.position > 0 || undo != nil || suggestion != nil || proofTask != nil { invalidate() }
            return false
        }
        let pid = app.processIdentifier
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let mods = event.flags.intersection(ModifierDoubleTap.chordModifiers)
        let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        if preferences.shortcut.matches(key: key, modifiers: mods) {
            if !repeated {
                invalidate()
                let generation = epoch.get()
                proofTask = Task { [weak self] in await self?.proofread(pid: pid, generation: generation) }
            }
            return true
        }
        if key == KeyCode.z, mods == [.maskCommand], let record = undo,
           record.field.pid == pid, record.epoch == epoch.get(), Date().timeIntervalSince(record.date) < 30 {
            invalidate()
            let generation = epoch.get()
            Task { [weak self] in await self?.undoEdit(record, generation: generation) }
            return true
        }
        if key == KeyCode.tab, mods.isEmpty, let (field, ending) = suggestion, field.pid == pid {
            invalidate()
            let generation = epoch.get()
            Task { [weak self] in
                _ = await self?.apply(ending, to: field, range: field.selection, generation: generation, originalWord: nil)
            }
            return true
        }

        let generation = advance()
        lastKeyAt = .now
        proofTask?.cancel()
        proofTask = nil
        if status == "Proofreading…" { status = "" }
        automaticTask?.cancel()
        hideCompletion()
        undo = nil
        guard mods.isSubset(of: [.maskShift]), preferences.enabled || preferences.autocomplete else {
            invalidate()
            return false
        }

        if let delimiter = Self.delimiter(key: key, shifted: mods.contains(.maskShift)) {
            keys.boundary(delimiter)
            if preferences.enabled, !keys.marks.isEmpty, boundaryTask == nil {
                queueBoundaries(pid: pid, delay: delimiter == "." ? .milliseconds(170) : .milliseconds(46))
            }
        } else if Self.letterKeys.contains(key) {
            keys.letter()
            if preferences.autocomplete {
                completionTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(215))
                    guard !Task.isCancelled else { return }
                    await self?.complete(pid: pid, generation: generation)
                }
            }
        } else {
            invalidate()
        }
        return false
    }

    // ANSI physical key codes are used only to account for recent typing.
    // The Accessibility read still has to contain the exact delimiter.
    private static let letterKeys: Set<Int64> = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15,
                                                16, 17, 31, 32, 34, 35, 37, 38, 40, 45, 46]
    static func delimiter(key: Int64, shifted: Bool) -> Character? {
        switch (key, shifted) {
        case (KeyCode.space, _): return " "
        case (43, false): return ","
        case (47, false), (65, false): return "."
        case (41, false): return ";"
        case (44, true): return "?"
        case (18, true): return "!"
        default: return nil
        }
    }

    private func queueBoundaries(pid: pid_t, delay: Duration) {
        boundaryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.processBoundaries(pid: pid)
        }
    }

    private func read(_ pid: pid_t) async -> PersonalField? {
        await withCheckedContinuation { continuation in
            ax.async { continuation.resume(returning: PersonalField.snapshot(pid: pid)) }
        }
    }

    private func processBoundaries(pid: pid_t) async {
        let quietTime = Duration.milliseconds(44)
        let elapsed = lastKeyAt.duration(to: .now)
        if elapsed < quietTime {
            queueBoundaries(pid: pid, delay: quietTime - elapsed)
            return
        }
        let generation = epoch.get()
        let snapshot = await read(pid)
        guard !Task.isCancelled else { return }
        boundaryTask = nil
        guard epoch.get() == generation else {
            if !keys.marks.isEmpty, currentApp()?.processIdentifier == pid {
                queueBoundaries(pid: pid, delay: .milliseconds(12))
            }
            return
        }
        let marks = keys.takeMarks()
        guard let field = snapshot, field.selection.length == 0,
              currentApp()?.processIdentifier == pid, preferences.enabled else { return }
        let words = marks.compactMap {
            PersonalBoundaries.word(at: $0, position: keys.position, in: field.text, caret: field.selection.location)
        }
        var edits: [(PersonalBoundaries.Word, String)] = []
        var uncertain: (PersonalBoundaries.Word, [String])?
        for word in words {
            switch dictionary.correct(word.text, before: word.before, strength: preferences.strength, kept: preferences.kept) {
            case .unchanged: break
            case .replace(let value): edits.append((word, value))
            case .uncertain(let candidates):
                if let cached = inferred[cacheKey(word)] { edits.append((word, cached)) }
                else { uncertain = (word, candidates) }
            }
        }
        if let first = edits.first, let last = edits.last {
            let range = NSRange(location: first.0.range.location, length: NSMaxRange(last.0.range) - first.0.range.location)
            let corrected = NSMutableString(string: (field.text as NSString).substring(with: range))
            for (word, value) in edits.reversed() {
                corrected.replaceCharacters(in: NSRange(location: word.range.location - range.location,
                                                         length: word.range.length), with: value)
            }
            _ = await apply(corrected as String, to: field, range: range, generation: generation,
                            originalWord: edits.count == 1 ? first.0.text : nil)
        } else if let (word, options) = uncertain, preferences.source(.typing) != .off {
            automaticTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(190))
                guard !Task.isCancelled else { return }
                await self?.inferWord(word, choices: options, field: field, generation: generation)
            }
        }
    }

    private func cacheKey(_ word: PersonalBoundaries.Word) -> String {
        let previous = word.before.lowercased().split(whereSeparator: { !$0.isLetter }).suffix(2)
        return (previous + [Substring(word.text)]).joined(separator: " ")
    }

    private func inferWord(_ word: PersonalBoundaries.Word, choices: [String], field: PersonalField, generation: Int) async {
        guard epoch.get() == generation, currentApp()?.processIdentifier == field.pid,
              let live = await read(field.pid), field.matches(live), epoch.get() == generation,
              !PersonalProofreading.containsSensitiveText(word.before) else { return }
        let context = word.before.split(whereSeparator: \.isWhitespace).suffix(5)
            .filter { PersonalSpelling.isWord(String($0)) }.joined(separator: " ")
        let prompt = "Preceding words: \(context)\nPossible spellings: \(choices.joined(separator: ", "))\nWord: \(word.text)"
        let reply = try? await inference.edit(prompt,
            instruction: "Return only the corrected spelling of Word, or the original word when unsure. Preserve names and slang.",
            role: .typing, source: preferences.source(.typing), localID: preferences.typingLocal,
            cloud: preferences.cloudConfig(.typing), maxTokens: 20)
        guard !Task.isCancelled, let reply, let fix = dictionary.acceptsInference(reply, for: word.text, candidates: choices) else { return }
        if inferred.count >= 256 { inferred.removeAll(keepingCapacity: true) }
        inferred[cacheKey(word)] = fix
        _ = await apply(fix, to: field, range: word.range, generation: generation, originalWord: word.text)
    }

    private func proofread(pid: pid_t, generation: Int) async {
        guard currentApp()?.processIdentifier == pid, let field = await read(pid),
              !Task.isCancelled, epoch.get() == generation else { return }
        guard let target = field.proofreadingRange() else {
            status = "Select a passage of up to 1,800 characters to proofread."
            return
        }
        let original = (field.text as NSString).substring(with: target)
        guard !PersonalProofreading.containsSensitiveText(original) else {
            status = "Proofreading skipped a passage that looks like credentials."
            return
        }
        let kept = preferences.kept
        let local = PersonalProofreading.local(original, dictionary: dictionary, kept: kept)
        var result = local
        var usedFallback = false
        let source = preferences.source(.proof)
        if source != .off {
            status = "Proofreading…"
            let reply = try? await inference.edit(local, instruction: PersonalProofreading.instruction,
                role: .proof, source: source, localID: preferences.proofLocal,
                cloud: preferences.cloudConfig(.proof), maxTokens: min(1200, max(80, local.utf8.count / 2 + 64)))
            if let output = reply?.trimmingCharacters(in: .newlines),
               PersonalProofreading.accepts(output, comparedWith: local, kept: kept) {
                result = output
            } else {
                usedFallback = true
            }
        }
        guard !Task.isCancelled, epoch.get() == generation else { return }
        guard result != original else {
            status = usedFallback ? "Model unavailable or edit rejected. Local check found no changes." : "No proofreading changes."
            return
        }
        if await apply(result, to: field, range: target, generation: generation, originalWord: nil) {
            status = usedFallback ? "Proofread with the local dictionary. ⌘Z to undo." : "Proofread. ⌘Z to undo."
        } else if epoch.get() == generation {
            status = "Couldn’t replace text in this field."
        }
    }

    private func apply(_ replacement: String, to field: PersonalField, range: NSRange, generation: Int,
                       originalWord: String?) async -> Bool {
        let delta = replacement.utf16.count - range.length
        let caret = field.selection.location < NSMaxRange(range)
            ? range.location + replacement.utf16.count : field.selection.location + delta
        guard let after = await replace(replacement, in: field, range: range, caret: caret, generation: generation),
              epoch.get() == generation else { return false }
        status = ""
        let original = (field.text as NSString).substring(with: range)
        undo = Undo(field: after, range: NSRange(location: range.location, length: replacement.utf16.count),
                    original: original, word: originalWord, epoch: generation, date: Date())
        if let originalWord { lastCorrection = (originalWord, Date()) }
        return true
    }

    private func replace(_ replacement: String, in field: PersonalField, range: NSRange, caret: Int,
                         generation: Int) async -> PersonalField? {
        guard currentApp()?.processIdentifier == field.pid, epoch.get() == generation else { return nil }
        let epoch = epoch
        return await withCheckedContinuation { continuation in
            ax.async {
                continuation.resume(returning: field.replacing(range, with: replacement, caret: caret) {
                    epoch.get() == generation
                })
            }
        }
    }

    private func undoEdit(_ record: Undo, generation: Int) async {
        let caret = record.field.selection.location >= NSMaxRange(record.range)
            ? record.field.selection.location - record.range.length + record.original.utf16.count
            : record.range.location + record.original.utf16.count
        guard await replace(record.original, in: record.field, range: record.range, caret: caret,
                            generation: generation) != nil else { return }
        if let word = record.word { preferences.keep(word) }
        status = record.word == nil ? "Edit undone." : "Correction undone and spelling remembered."
    }

    private func complete(pid: pid_t, generation: Int) async {
        guard let field = await read(pid), !Task.isCancelled, epoch.get() == generation,
              field.selection.length == 0, currentApp()?.processIdentifier == pid,
              let context = AXText.context(for: field.element), let rect = context.caretRect,
              let ending = WordCompletion.suggestion(text: context.textBeforeCaret, after: context.textAfterCaret,
                                                     ngram: .shared),
              !preferences.kept.contains(SpellChecker.trailingWord(of: context.textBeforeCaret).lowercased()) else { return }
        if overlay == nil { overlay = SuggestionWindow() }
        suggestion = (field, ending)
        overlay?.show(mode: .suggestion(ending), at: rect, host: context.host)
    }
}
