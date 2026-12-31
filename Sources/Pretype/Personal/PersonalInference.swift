import Foundation
import Observation

enum PersonalSource: String, CaseIterable {
    case off = "Off"
    case local = "Local"
    case cloud = "Cloud"
}

enum PersonalRole: String, CaseIterable {
    case typing = "Autocorrect"
    case proof = "Proofreading"
}

struct PersonalModel: Identifiable {
    let id: String
    let name: String
    let bytes: Int64
    let memory: String

    static let all = [
        Self(id: "mlx-community/Qwen2.5-0.5B-Instruct-4bit", name: "Qwen 2.5 0.5B", bytes: 287_926_944, memory: "1–2 GB"),
        Self(id: "mlx-community/Qwen3.5-2B-4bit", name: "Qwen 3.5 2B", bytes: 1_749_071_936, memory: "3–5 GB"),
        Self(id: "mlx-community/gemma-4-e2b-it-4bit", name: "Gemma 4 E2B", bytes: 3_583_069_162, memory: "5–7 GB")
    ]

    var size: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal) }
    var repo: String { ModelCatalog.repo(for: id) }
    var downloaded: Bool { ModelStorage.localSnapshot(for: id) != nil }
}

enum PersonalInferenceError: LocalizedError {
    case unavailable, invalidEndpoint, busy, incompleteDownload

    var errorDescription: String? {
        switch self {
        case .unavailable: return "Choose a downloaded local model or configure cloud inference."
        case .invalidEndpoint: return "Enter an HTTPS API base URL. HTTP is available for loopback servers."
        case .busy: return "An inference request is still finishing."
        case .incompleteDownload: return "The download did not produce a complete model."
        }
    }
}

@MainActor @Observable
final class PersonalInference {
    static let providers = APIProvider.offering(.text).filter { $0.id != "chatgpt" }

    private(set) var downloading: String?
    private(set) var progress = 0.0
    private(set) var installed: Set<String> = []
    private(set) var running = false
    private(set) var message = ""
    private var downloadTask: Task<Void, Never>?
    private var localEngine: (id: String, engine: MLXEngine)?
    private var unload: Task<Void, Never>?

    func refresh() {
        installed = Set(PersonalModel.all.filter(\.downloaded).map(\.id))
    }

    func download(_ model: PersonalModel) {
        guard downloading == nil, !model.downloaded, let directory = ModelStorage.cacheDirectory(repo: model.repo) else { return }
        guard ModelStorage.hasRoom(for: model.bytes, at: directory) else {
            message = "There is insufficient free space for \(model.name)."
            return
        }
        downloading = model.id
        message = ""
        progress = 0
        downloadTask = Task { [weak self] in
            guard let self else { return }
            defer {
                downloading = nil
                downloadTask = nil
                refresh()
            }
            do {
                try await ModelStorage.downloadSnapshot(repo: model.repo) { [weak self] progress in
                    let fraction = progress.fractionCompleted
                    Task { @MainActor in
                        guard self?.downloading == model.id else { return }
                        self?.progress = min(1, max(0, fraction))
                    }
                }
                guard model.downloaded else { throw PersonalInferenceError.incompleteDownload }
                message = "\(model.name) is ready."
            } catch {
                message = Task.isCancelled || error is CancellationError ? "Download canceled." : "Download failed. \(error.localizedDescription)"
            }
        }
    }

    func cancelDownload() { downloadTask?.cancel() }

    func delete(_ model: PersonalModel) {
        guard downloading == nil, !running else { return }
        if localEngine?.id == model.id { release() }
        do {
            try ModelStorage.delete(repo: model.repo)
            message = "\(model.name) was removed."
        } catch {
            message = "Couldn’t remove \(model.name). \(error.localizedDescription)"
        }
        refresh()
    }

    func release() {
        unload?.cancel()
        localEngine?.engine.shutdown()
        localEngine = nil
    }

    func edit(_ input: String, instruction: String, role: PersonalRole, source: PersonalSource,
              localID: String, cloud: APIConfig, maxTokens: Int) async throws -> String {
        guard !running else { throw PersonalInferenceError.busy }
        guard !PersonalProofreading.containsSensitiveText(input) else { return "" }
        running = true
        defer { running = false }

        switch source {
        case .off:
            throw PersonalInferenceError.unavailable
        case .cloud:
            let endpoint = try Self.endpoint(cloud)
            return try await APIClient.chat(endpoint, system: instruction, user: input,
                                            maxTokens: maxTokens, timeout: role == .typing ? 8 : 25,
                                            mustAnswer: role == .proof, session: PersonalCloudSession.session)
        case .local:
            guard let model = PersonalModel.all.first(where: { $0.id == localID }), model.downloaded else {
                throw PersonalInferenceError.unavailable
            }
            unload?.cancel()
            if localEngine?.id != model.id {
                release()
                let engine = MLXEngine(modelID: model.id, load: { repo, _, blueprints, tokenizers, progress in
                    try await MLXEngine.loadModel(repo: repo, vlm: false, tokenizers: tokenizers, blueprints: blueprints,
                                                  downloadedOnly: true, progressHandler: progress).container
                }, personal: true)
                localEngine = (model.id, engine)
            }
            guard let engine = localEngine?.engine else { throw PersonalInferenceError.unavailable }
            defer {
                unload = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(60))
                    guard !Task.isCancelled else { return }
                    self?.release()
                }
            }
            return try await engine.personalEdit(prompt: "\(instruction)\n\nText:\n\(input)",
                                                 maxTokens: maxTokens, copiesInput: role == .proof)
        }
    }

    static func endpoint(_ config: APIConfig) throws -> APIEndpoint {
        let endpoint = try config.endpoint(keychainAccount: "personal.\(config.provider)")
        guard let parts = URLComponents(url: endpoint.baseURL, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              endpoint.baseURL.scheme == "https" || config.isLocal else { throw PersonalInferenceError.invalidEndpoint }
        return endpoint
    }
}

private final class PersonalCloudSession: NSObject, URLSessionTaskDelegate, Sendable {
    static let session = URLSession(configuration: .ephemeral, delegate: PersonalCloudSession(), delegateQueue: nil)

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
