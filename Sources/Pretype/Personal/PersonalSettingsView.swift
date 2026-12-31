import SwiftUI
import UniformTypeIdentifiers

struct PersonalSettingsView: View {
    @Bindable var typing: PersonalTyping
    @Bindable var preferences: PersonalPreferences
    @Bindable var models: PersonalInference
    @State private var tab = "Typing"
    @State private var newWord = ""
    @State private var key = ""
    @State private var keyStatus = ""
    @State private var pendingDeletion: PersonalModel?

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings section", selection: $tab) {
                ForEach(["Typing", "Inference", "Dictionary & Apps"], id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding([.horizontal, .top], 18)
            Form {
                    switch tab {
                    case "Inference": inference
                    case "Dictionary & Apps": dictionary
                    default: typingSettings
                    }
            }
            .formStyle(.grouped)
        }
        .frame(width: 560, height: 570)
        .onAppear { models.refresh() }
        .confirmationDialog("Remove \(pendingDeletion?.name ?? "model") from the Hugging Face cache?",
                            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
                            titleVisibility: .visible) {
            if let model = pendingDeletion {
                Button("Remove Model", role: .destructive) { models.delete(model); pendingDeletion = nil }
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: {
            Text("Other local tools using this shared cache may need to download it again.")
        }
    }

    private var typingSettings: some View {
        Group {
            Section("Autocorrect") {
                Toggle("Correct spelling on Space and punctuation", isOn: $preferences.enabled)
                Picker("Correction strength", selection: $preferences.strength) {
                    ForEach(CorrectionStrength.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("Show word autocomplete", isOn: $preferences.autocomplete)
                if preferences.autocomplete { Text("Press Tab to accept a word.").foregroundStyle(.secondary) }
            }
            Section("Proofreading") {
                Picker("Global shortcut", selection: $preferences.shortcut) {
                    ForEach(ProofShortcut.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Text("Proofread selected text or the current paragraph. Press ⌘Z right after an edit to undo it. Undoing a single automatic correction also remembers the original spelling.")
                    .foregroundStyle(.secondary)
            }
            if !typing.tap.isActive {
                Section {
                    Button("Grant Accessibility…") { Permissions.openSettings() }
                    Text("Allow Pretype Personal in Privacy & Security so it can edit text in other apps.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var inference: some View {
        Group {
            Section("Use a model for") {
                role("Uncertain autocorrections", source: $preferences.typingSource,
                     local: $preferences.typingLocal, cloud: $preferences.typingModel)
                role("Proofreading", source: $preferences.proofSource,
                     local: $preferences.proofLocal, cloud: $preferences.proofModel)
            }
            Section("Local models") {
                ForEach(PersonalModel.all) { model in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(model.name)
                                Text("\(model.size) download · \(model.memory) estimated memory")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if models.downloading == model.id {
                                Button("Cancel", action: models.cancelDownload)
                            } else if models.installed.contains(model.id) {
                                Button("Remove…") { pendingDeletion = model }
                                    .disabled(models.downloading != nil || models.running)
                            } else {
                                Button("Download") { models.download(model) }.disabled(models.downloading != nil)
                            }
                        }
                        if models.downloading == model.id {
                            if models.progress == 0 { ProgressView() }
                            else { ProgressView(value: models.progress) }
                        }
                    }
                }
                if !models.message.isEmpty { Text(models.message).foregroundStyle(.secondary) }
            }
            Section("Cloud") {
                Toggle("Allow selected tasks to send text to the provider", isOn: $preferences.cloudEnabled)
                if preferences.cloudEnabled {
                    Picker("Provider", selection: $preferences.provider) {
                        ForEach(PersonalInference.providers) { Text($0.name).tag($0.id) }
                    }
                    .onChange(of: preferences.provider) { _, id in
                        let provider = APIProvider.named(id)
                        preferences.endpoint = provider.baseURL
                        preferences.typingModel = provider.textModel ?? ""
                        preferences.proofModel = provider.textModel ?? ""
                        key = ""
                        keyStatus = ""
                    }
                    TextField("API base URL", text: $preferences.endpoint, prompt: Text("https://server.example/v1"))
                    SecureField("API key", text: $key)
                    HStack {
                        Button("Save Key") {
                            let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
                            APIKeychain.set(value, for: preferences.keychainAccount)
                            keyStatus = APIKeychain.key(for: preferences.keychainAccount) == value ? "Key saved." : "Keychain could not save the key."
                            key = ""
                        }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Remove Key") {
                            APIKeychain.set(nil, for: preferences.keychainAccount)
                            key = ""
                            keyStatus = APIKeychain.key(for: preferences.keychainAccount) == nil ? "Key removed." : "Keychain could not remove the key."
                        }
                        Text(keyStatus).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func role(_ title: String, source: Binding<PersonalSource>, local: Binding<String>, cloud: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(title, selection: source) {
                ForEach(PersonalSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if source.wrappedValue == .local {
                Picker("Active local model", selection: local) {
                    Text("Choose a downloaded model").tag("")
                    ForEach(PersonalModel.all) { model in
                        if models.installed.contains(model.id) || local.wrappedValue == model.id {
                            Text(model.name + (models.installed.contains(model.id) ? "" : " (not downloaded)")).tag(model.id)
                        }
                    }
                }
            } else if source.wrappedValue == .cloud {
                TextField("Cloud model ID", text: cloud)
                if !preferences.cloudEnabled { Text("Enable Cloud below to use this model.").foregroundStyle(.secondary) }
            }
        }
    }

    private var dictionary: some View {
        Group {
            Section("Personal dictionary") {
                HStack {
                    TextField("Spelling to keep", text: $newWord)
                        .onSubmit(addWord)
                    Button("Add", action: addWord)
                }
                ForEach(preferences.kept.sorted(), id: \.self) { word in
                    HStack {
                        Text(word)
                        Spacer()
                        Button("Remove") { preferences.kept.remove(word) }
                    }
                }
            }
            Section("Excluded apps") {
                Button("Add Application…", action: addApp)
                Text("Terminal apps, code editors and password managers are excluded automatically.")
                    .foregroundStyle(.secondary)
                ForEach(preferences.excluded, id: \.self) { app in
                    HStack {
                        Text(app)
                        Spacer()
                        Button("Remove") { preferences.excluded.removeAll { $0 == app } }
                    }
                }
            }
        }
    }

    private func addWord() {
        preferences.keep(newWord)
        newWord = ""
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.begin { result in
            guard result == .OK else { return }
            let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
            preferences.excluded = Array(Set(preferences.excluded + ids)).sorted()
        }
    }
}
