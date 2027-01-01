import AudioAnalysis
import Foundation
#if canImport(FoundationNetworking)
import AudioAnalysis
import FoundationNetworking
#endif
/// The session for every call to an AI server. A redirect is followed only when it stays on the same host, does not
/// go from https back to http and passes the same check as the first address. Without this a server (or an address
/// that redirects) could send the request, and the key in its headers, on to another machine.
enum LLMRedirectGuard {
    static func allows(from original: URL?, to target: URL?) -> Bool {
        guard let original, let target,
              URLSafety.validateOutboundURL(target.absoluteString, allowPrivateLAN: true) != nil,
              target.host?.lowercased() == original.host?.lowercased() else { return false }
        return !(original.scheme?.lowercased() == "https" && target.scheme?.lowercased() != "https")
    }

    private final class Delegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(LLMRedirectGuard.allows(from: task.originalRequest?.url, to: request.url) ? request : nil)
        }
    }

    static let session = URLSession(configuration: .ephemeral, delegate: Delegate(), delegateQueue: nil)
}

// MARK: - Config

public struct LLMConfig: Sendable {
    public enum Provider: String, Sendable, CaseIterable {
        case ollama            = "Ollama"
        case appleIntelligence = "Apple Intelligence"
        case anthropic         = "Anthropic"
        case openai            = "OpenAI"
        case gemini            = "Gemini"
        case mistral           = "Mistral"
        case custom            = "Custom"

        /// Cloud providers authenticate with an API key; Ollama and Apple Intelligence are local.
        public var needsAPIKey: Bool { self != .ollama && self != .appleIntelligence }
        /// Self-hosted providers expose a configurable base URL.
        public var usesBaseURL: Bool { self == .ollama || self == .custom }

        /// A sane default model id when the user hasn't chosen one. Ollama's
        /// default is the 8B Qwen: noticeably better Dutch + far fewer invented
        /// words than the 4B for the radio titles, and at Q4 (~5-6 GB resident)
        /// it still fits a 16 GB Mac mini next to Roon Core.
        public var defaultModel: String {
            switch self {
            case .ollama:            "qwen3:8b"
            case .appleIntelligence: "on-device"
            case .anthropic:         "claude-haiku-4-5-20251001"
            case .openai:            "gpt-4.1-mini"
            case .gemini:            "gemini-2.5-flash"
            case .mistral:           "mistral-small-latest"
            case .custom:            ""
            }
        }
    }
    public var provider: Provider
    public var baseURL: String
    public var model: String
    public var apiKey: String

    /// False only for the Ollama that a fresh install falls back to: nobody chose it, and nothing says that an Ollama
    /// runs at that address. A config built by hand (tests, per-feature overrides) is an explicit choice.
    public var explicitlyChosen: Bool

    /// True when the AI can be used: a provider with a key, Apple Intelligence, or Ollama that the user saved.
    /// (Apple Intelligence may still be unavailable on this Mac; `LLMConfigStore.isUsable` checks that too.)
    public var isConfigured: Bool {
        switch provider {
        case .ollama: return explicitlyChosen
        case .appleIntelligence: return true
        default: return !apiKey.isEmpty
        }
    }

    public init(
        provider: Provider = .ollama,
        baseURL: String   = "http://localhost:11434",
        model: String   = "qwen3:8b",
        apiKey: String   = "",
        explicitlyChosen: Bool = true
    ) {
        self.provider = provider
        self.baseURL  = baseURL
        self.model    = model
        self.apiKey   = apiKey
        self.explicitlyChosen = explicitlyChosen
    }

    /// The model id to send: the configured one, else the provider default.
    public var effectiveModel: String {
        let m = model.trimmingCharacters(in: .whitespaces)
        return m.isEmpty ? provider.defaultModel : m
    }
}

// MARK: - Config store (UserDefaults + Keychain)

public enum LLMConfigStore {

    public static func load() -> LLMConfig {
        let d = UserDefaults.standard
        let saved = LLMConfig.Provider(rawValue: d.string(forKey: "llm_provider") ?? "")
        let p = saved ?? .ollama
        return LLMConfig(
            provider: p,
            baseURL: d.string(forKey: "llm_base_url") ?? "http://localhost:11434",
            model: d.string(forKey: "llm_model")    ?? "qwen3:8b",
            apiKey: KeychainStore.load(key: "llm_apikey_\(p.rawValue)") ?? "",
            explicitlyChosen: saved != nil
        )
    }

    /// Whether the AI can really be used now. What `llm_configured` in `/api/config` and `/api/health` reports.
    public static func isUsable(_ config: LLMConfig = load()) -> Bool {
        guard config.isConfigured else { return false }
        return config.provider != .appleIntelligence || EditorialTranslator.isAppleIntelligenceAvailable
    }

    public static func save(_ c: LLMConfig) {
        let d = UserDefaults.standard
        d.set(c.provider.rawValue, forKey: "llm_provider")
        d.set(c.baseURL, forKey: "llm_base_url")
        d.set(c.model, forKey: "llm_model")
        if !c.apiKey.isEmpty {
            KeychainStore.save(key: "llm_apikey_\(c.provider.rawValue)", value: c.apiKey)
            if c.provider == .custom, let origin = LLMKeyBinding.origin(c.baseURL) {
                LLMKeyBinding.origins = (LLMKeyBinding.origins ?? []).union([origin])
            }
        }
    }

    /// Save an API key for a specific provider (only writes when non-empty).
    /// Returns false when the key could not be stored (full disk, read-only folder), so that the caller can say so.
    @discardableResult
    public static func saveAPIKey(_ apiKey: String, for provider: LLMConfig.Provider) -> Bool {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return KeychainStore.save(key: "llm_apikey_\(provider.rawValue)", value: trimmed)
    }

    public static func hasAPIKey(for provider: LLMConfig.Provider) -> Bool {
        !(KeychainStore.load(key: "llm_apikey_\(provider.rawValue)") ?? "").isEmpty
    }

    public static func configuredProviders() -> [String] {
        LLMConfig.Provider.allCases.filter { !$0.needsAPIKey || hasAPIKey(for: $0) }.map(\.rawValue)
    }

    public static func loadFeatureSettings() -> [LLMFeature: LLMFeatureSetting] {
        var out: [LLMFeature: LLMFeatureSetting] = [:]
        for feature in LLMFeature.allCases { out[feature] = LLMFeatureSetting() }
        guard let data = UserDefaults.standard.data(forKey: "llm_feature_settings"),
              let decoded = try? JSONDecoder().decode([String: LLMFeatureSetting].self, from: data) else {
            return out
        }
        for feature in LLMFeature.allCases {
            if let saved = decoded[feature.rawValue] {
                out[feature] = saved
            }
        }
        return out
    }

    public static func saveFeatureSettings(_ settings: [LLMFeature: LLMFeatureSetting]) {
        var encoded: [String: LLMFeatureSetting] = [:]
        for feature in LLMFeature.allCases {
            encoded[feature.rawValue] = settings[feature] ?? LLMFeatureSetting()
        }
        if let data = try? JSONEncoder().encode(encoded) {
            UserDefaults.standard.set(data, forKey: "llm_feature_settings")
        }
    }

    public static func isEnabled(for purpose: LLMUsage.Purpose) -> Bool {
        guard let feature = LLMFeature.from(purpose: purpose) else { return true }
        return loadFeatureSettings()[feature]?.enabled ?? true
    }

    /// Resolves the effective provider/model/key for a given purpose, returning `nil` if the user disabled that feature.
    public static func resolve(for purpose: LLMUsage.Purpose, base: LLMConfig = load()) -> LLMConfig? {
        guard let feature = LLMFeature.from(purpose: purpose) else { return base }
        let setting = loadFeatureSettings()[feature] ?? LLMFeatureSetting()
        guard setting.enabled else { return nil }
        let provName = setting.provider.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelName = setting.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlOverride = setting.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !provName.isEmpty || !modelName.isEmpty || !urlOverride.isEmpty else {
            return base
        }
        let provider = LLMConfig.Provider.allCases.first { $0.rawValue.lowercased() == provName.lowercased() } ?? base.provider
        let apiKey = (provider == base.provider && !base.apiKey.isEmpty)
            ? base.apiKey
            : (KeychainStore.load(key: "llm_apikey_\(provider.rawValue)") ?? "")
        let resolvedURL: String
        if !urlOverride.isEmpty {
            resolvedURL = urlOverride
        } else if provider == .ollama {
            resolvedURL = base.provider == .ollama && !base.baseURL.isEmpty ? base.baseURL : "http://localhost:11434"
        } else if provider == .custom {
            resolvedURL = base.baseURL
        } else {
            resolvedURL = ""
        }
        let resolvedModel: String
        if !modelName.isEmpty {
            resolvedModel = modelName
        } else if provider == base.provider {
            resolvedModel = base.model
        } else {
            resolvedModel = provider.defaultModel
        }
        return LLMConfig(provider: provider, baseURL: resolvedURL, model: resolvedModel, apiKey: apiKey)
    }

    public static func fetchOllamaModels(baseURL: String) async -> [String] {
        guard let url = URL(string: "\(baseURL)/api/tags") else { return [] }
        guard let (data, _) = try? await LLMRedirectGuard.session.data(from: url),
              let json   = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]]
        else { return [] }
        return models.compactMap { $0["name"] as? String }
    }
}

// MARK: - Per-feature AI routing & cost control

public enum LLMFeature: String, Sendable, CaseIterable, Codable {
    case mix
    case host
    case prompt
    case album
    case discovery
    case chat

    public static func from(purpose: LLMUsage.Purpose) -> LLMFeature? {
        switch purpose {
        case .mix, .scheduled: .mix
        case .host: .host
        case .prompt: .prompt
        case .album: .album
        case .discovery: .discovery
        case .chat: .chat
        case .test, .other: nil
        }
    }
}

public struct LLMFeatureSetting: Sendable, Equatable, Codable {
    public var enabled: Bool
    /// Empty string inherits the main provider.
    public var provider: String
    /// Empty string inherits the main model (or the override provider's default model).
    public var model: String
    /// Optional base URL override (used for `Ollama` or `Custom`).
    public var baseURL: String

    public init(enabled: Bool = true, provider: String = "", model: String = "", baseURL: String = "") {
        self.enabled = enabled
        self.provider = provider
        self.model = model
        self.baseURL = baseURL
    }

    public var cacheTag: String {
        "\(enabled ? "1" : "0"):\(provider):\(model):\(baseURL)"
    }
}

// MARK: - Tool calling types

/// A function the model may call. Parameters are a flat, typed list — enough for
/// the chat DJ's tools and simple to encode as JSON Schema for any provider.
public struct LLMTool: Sendable, Equatable {
    public struct Param: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case string, integer, boolean, stringArray, integerArray }
        public let name: String
        public let kind: Kind
        public let description: String
        public let required: Bool
        public let allowed: [String]

        public init(_ name: String, _ kind: Kind, _ description: String,
                    required: Bool = false, allowed: [String] = []) {
            self.name = name; self.kind = kind; self.description = description
            self.required = required; self.allowed = allowed
        }
    }

    public let name: String
    public let description: String
    public let params: [Param]

    public init(name: String, description: String, params: [Param] = []) {
        self.name = name; self.description = description; self.params = params
    }

    /// OpenAI-style `{"type":"function","function":{…}}` entry.
    var openAIDefinition: [String: Any] {
        var properties: [String: Any] = [:]
        for p in params {
            var schema: [String: Any]
            switch p.kind {
            case .string:       schema = ["type": "string"]
            case .integer:      schema = ["type": "integer"]
            case .boolean:      schema = ["type": "boolean"]
            case .stringArray:  schema = ["type": "array", "items": ["type": "string"]]
            case .integerArray: schema = ["type": "array", "items": ["type": "integer"]]
            }
            schema["description"] = p.description
            if !p.allowed.isEmpty { schema["enum"] = p.allowed }
            properties[p.name] = schema
        }
        return [
            "type": "function",
            "function": [
                "name": name,
                "description": description,
                "parameters": [
                    "type": "object",
                    "properties": properties,
                    "required": params.filter(\.required).map(\.name)
                ] as [String: Any]
            ] as [String: Any]
        ]
    }
}

/// One call the model asked for. `argumentsJSON` is the raw JSON object text.
public struct LLMToolCall: Sendable, Equatable {
    public let id: String
    public let name: String
    public let argumentsJSON: String

    public init(id: String, name: String, argumentsJSON: String) {
        self.id = id; self.name = name; self.argumentsJSON = argumentsJSON
    }

    /// The arguments as a dictionary; `[:]` when they are missing or not an object.
    public var arguments: [String: Any] {
        guard let data = argumentsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return obj
    }
}

/// A message in a multi-turn, tool-using conversation.
public struct LLMChatMessage: Sendable, Equatable {
    public enum Role: String, Sendable { case system, user, assistant, tool }
    public var role: Role
    public var content: String
    /// Calls an assistant message made (assistant only).
    public var toolCalls: [LLMToolCall]
    /// The call a tool message answers (tool only).
    public var toolCallID: String?

    public init(role: Role, content: String, toolCalls: [LLMToolCall] = [], toolCallID: String? = nil) {
        self.role = role; self.content = content
        self.toolCalls = toolCalls; self.toolCallID = toolCallID
    }

    public static func system(_ s: String) -> Self { .init(role: .system, content: s) }
    public static func user(_ s: String) -> Self { .init(role: .user, content: s) }
    public static func tool(_ s: String, callID: String) -> Self { .init(role: .tool, content: s, toolCallID: callID) }
}

/// The model's answer: text, tool calls, or both.
public struct LLMChatReply: Sendable, Equatable {
    public let text: String
    public let toolCalls: [LLMToolCall]
}

// MARK: - Client

public actor LLMClient {

    public static let shared = LLMClient()

    private var usageLog: RunLogStore?
    private let session: URLSession

    /// `session` is only given in tests; the app always uses the one that guards redirects.
    init(session: URLSession = LLMRedirectGuard.session) { self.session = session }

    /// True when the owner's monthly limit is used up. A test replaces it, so no test reads the real usage log.
    nonisolated(unsafe) static var budgetExhausted: @Sendable () -> Bool = { LLMBudget.isExhausted() }

    /// One place that keeps every AI feature within the monthly limit. Only a provider that is paid per call counts:
    /// a local model costs nothing, and the connection test must keep working so that a key can be checked.
    static func checkBudget(provider: LLMConfig.Provider, purpose: LLMUsage.Purpose) throws {
        guard purpose != .test, provider.needsAPIKey, budgetExhausted() else { return }
        throw LLMError.overBudget
    }

    /// Counts the tokens of every answer from here on, for `GET /api/usage`. Off until the server turns it on.
    public func logUsage(to store: RunLogStore?) { usageLog = store }

    /// Returns the LLM's text response.
    ///
    /// - jsonMode: ask the provider for guaranteed-JSON output (Ollama `format`,
    ///   OpenAI/Gemini `response_format`). Anthropic has no safe equivalent on
    ///   Claude 4.5+, so it relies on the prompt + the downstream regex extractor.
    /// - temperature: lower (~0.2) for faithful analysis/curation, higher (~0.8)
    ///   for creative titles. `nil` = provider default.
    /// - maxTokens: response cap; small for numbers-only curation, larger for prose.
    public func complete(
        system: String, user: String, config: LLMConfig,
        jsonMode: Bool = false, temperature: Double? = nil, maxTokens: Int = 1024,
        purpose: LLMUsage.Purpose = .other
    ) async throws -> String {
        guard LLMConfigStore.isEnabled(for: purpose) else {
            throw LLMError.featureDisabled(LLMFeature.from(purpose: purpose)?.rawValue ?? purpose.rawValue)
        }
        try Self.checkBudget(provider: config.provider, purpose: purpose)
        switch config.provider {
        case .ollama:
            return try await ollamaChat(system: system, user: user, config: config,
                                        jsonMode: jsonMode, temperature: temperature, maxTokens: maxTokens)
        case .appleIntelligence:
            await EditorialTranslator.shared.beginInteractive()
            let text = await EditorialTranslator.shared.completeOnDevice(system: system, user: user)
            await EditorialTranslator.shared.endInteractive()
            guard let text else { throw LLMError.invalidResponse }
            return text
        case .anthropic:
            return try await anthropicMessages(system: system, user: user, config: config,
                                               temperature: temperature, maxTokens: maxTokens, purpose: purpose)
        case .openai, .custom, .gemini, .mistral:
            return try await openAICompletions(system: system, user: user, config: config,
                                               jsonMode: jsonMode, temperature: temperature, maxTokens: maxTokens, purpose: purpose)
        }
    }

    public struct CompletionWithUsage: Sendable {
        public let text: String
        public let promptTokens: Int
        public let completionTokens: Int
        public let finishReason: String?
        public let retriedAfterTruncation: Bool
        /// The part of `promptTokens` that was billed at the lower price for repeated input.
        public var cachedTokens = 0

        public var totalTokens: Int { promptTokens + completionTokens }
    }

    /// Completes a prompt while returning exact token usage and retrying once if a reasoning model
    /// hits its output token cap (`finishReason == "length"` / `"max_tokens"`). Wasted tokens from
    /// the truncated attempt are summed into the returned usage so cost tracking stays honest.
    public func completeWithUsage(
        system: String, user: String, config: LLMConfig,
        jsonMode: Bool = false, temperature: Double? = nil, maxTokens: Int = 4096,
        timeout: TimeInterval? = nil, purpose: LLMUsage.Purpose = .other
    ) async throws -> CompletionWithUsage {
        guard LLMConfigStore.isEnabled(for: purpose) else {
            throw LLMError.featureDisabled(LLMFeature.from(purpose: purpose)?.rawValue ?? purpose.rawValue)
        }
        try Self.checkBudget(provider: config.provider, purpose: purpose)
        var totalPrompt = 0
        var totalCached = 0
        var totalCompletion = 0
        var retried = false
        for attempt in 0..<2 {
            var cap = attempt == 0 ? maxTokens : max(maxTokens * 2, 8192)
            var config = config
            // A model that thought until its room was gone does it again: ask one that does not think.
            if attempt == 1, let fallback = ModelCatalog.withoutReasoning(config) {
                Log.warning("LLM: \(config.effectiveModel) ran out of room while thinking; asking \(fallback)", category: .network)
                config.model = fallback
                cap = max(maxTokens, 8192)
            }
            let res = try await completeOnceWithUsage(
                system: system, user: user, config: config,
                jsonMode: jsonMode, temperature: temperature, maxTokens: cap, timeout: timeout, purpose: purpose
            )
            totalPrompt += res.tokens.input
            totalCached += res.tokens.cached
            totalCompletion += res.tokens.output
            let truncated = (res.finishReason == "length" || res.finishReason == "max_tokens")
            if truncated && attempt == 0 {
                retried = true
                continue
            }
            // Half an answer is not an answer: callers would parse whatever happened to fit.
            if truncated { throw LLMError.truncated }
            return CompletionWithUsage(
                text: res.text,
                promptTokens: totalPrompt,
                completionTokens: totalCompletion,
                finishReason: res.finishReason,
                retriedAfterTruncation: retried,
                cachedTokens: totalCached
            )
        }
        throw LLMError.invalidResponse
    }

    private func completeOnceWithUsage(
        system: String, user: String, config: LLMConfig,
        jsonMode: Bool, temperature: Double?, maxTokens: Int, timeout: TimeInterval?,
        purpose: LLMUsage.Purpose
    ) async throws -> (text: String, tokens: LLMUsage.Tokens, finishReason: String?) {
        switch config.provider {
        case .ollama:
            let text = try await ollamaChat(system: system, user: user, config: config,
                                            jsonMode: jsonMode, temperature: temperature, maxTokens: maxTokens)
            return (text, .init(), "stop")
        case .appleIntelligence:
            await EditorialTranslator.shared.beginInteractive()
            let text = await EditorialTranslator.shared.completeOnDevice(system: system, user: user)
            await EditorialTranslator.shared.endInteractive()
            guard let text else { throw LLMError.invalidResponse }
            return (text, .init(), "stop")
        case .anthropic:
            guard let url = URL(string: "https://api.anthropic.com/v1/messages") else { throw LLMError.badURL }
            let sysValue: Any = system.count >= 1024
                ? [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]]
                : system
            var body: [String: Any] = [
                "model": config.effectiveModel,
                "max_tokens": max(maxTokens, 1),
                "system": sysValue,
                "messages": [["role": "user", "content": user]],
            ]
            if let temperature { body["temperature"] = temperature }
            let data = try await send(jsonBody: body, to: url, headers: [
                "Content-Type": "application/json",
                "x-api-key": config.apiKey,
                "anthropic-version": "2023-06-01",
            ], provider: .anthropic, timeout: timeout, purpose: purpose)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let content = json["content"] as? [[String: Any]],
                  let text = (content.first { ($0["type"] as? String) == "text" }?["text"] as? String)
                    ?? (content.first?["text"] as? String) else { throw LLMError.invalidResponse }
            return (stripReasoning(text), LLMUsage.tokens(in: data) ?? .init(),
                    json["stop_reason"] as? String)
        case .openai, .custom, .gemini, .mistral:
            guard let url = URLSafety.validateOutboundURL(Self.openAIEndpoint(for: config), allowPrivateLAN: true) else { throw LLMError.badURL }
            var body: [String: Any] = [
                "model": config.effectiveModel,
                "messages": [
                    ["role": "system", "content": system],
                    ["role": "user", "content": user],
                ],
            ]
            Self.applySampling(to: &body, model: config.effectiveModel, temperature: temperature, maxTokens: maxTokens)
            if jsonMode { body["response_format"] = ["type": "json_object"] }
            let data = try await send(jsonBody: body, to: url, headers: [
                "Content-Type": "application/json",
                "Authorization": "Bearer \(config.apiKey)",
            ], provider: config.provider, timeout: timeout, purpose: purpose)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let msg = first["message"] as? [String: Any] else { throw LLMError.invalidResponse }
            let reason = first["finish_reason"] as? String
            // A model that thinks until its room is used up sends no text at all: that is an answer cut off, not a broken one.
            guard let text = Self.messageText(msg["content"]) ?? (reason == "length" ? "" : nil) else { throw LLMError.invalidResponse }
            return (stripReasoning(text), LLMUsage.tokens(in: data) ?? .init(), reason)
        }
    }

    /// Preload a local model so the first real `complete` doesn't pay the
    /// cold-start load cost. Only meaningful for Ollama; best-effort (errors
    /// swallowed — the real call surfaces any failure). `keep_alive` keeps the
    /// model resident for a burst of calls.
    public func warmUp(config: LLMConfig) async {
        guard config.provider == .ollama,
              let url = URL(string: "\(config.baseURL)/api/generate") else { return }
        let body: [String: Any] = ["model": config.effectiveModel, "keep_alive": "10m"]
        var req = URLRequest(url: url, timeoutInterval: 180)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await session.data(for: req)
    }

    /// Lightweight connectivity/credential probe used by the Settings "Test
    /// verbinding" button. Returns nil on success, or a Dutch error sentence.
    public func test(config: LLMConfig) async -> String? {
        do {
            // 128 tokens so a reasoning model (e.g. Gemini 2.5, deepseek-r1) has
            // room to emit the reply after any hidden thinking — an 8-token cap
            // can be fully consumed by thinking and read as a false failure.
            _ = try await complete(system: "You are a connection test. Reply with the single word OK.",
                                   user: "OK", config: config, temperature: 0, maxTokens: 128, purpose: .test)
            return nil
        } catch {
            return (error as? LLMError)?.errorDescription ?? error.localizedDescription
        }
    }

    // MARK: Ollama

    private func ollamaChat(
        system: String, user: String, config: LLMConfig,
        jsonMode: Bool, temperature: Double?, maxTokens: Int
    ) async throws -> String {
        guard let url = URLSafety.validateOutboundURL("\(config.baseURL)/api/chat", allowPrivateLAN: true) else { throw LLMError.badURL }
        var options: [String: Any] = ["num_ctx": 8192]
        if maxTokens > 0 { options["num_predict"] = maxTokens }
        if let temperature { options["temperature"] = temperature }
        var body: [String: Any] = [
            "model": config.effectiveModel,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ],
            "stream": false,
            "think": false,          // disable chain-of-thought for Qwen3 / deepseek-r1
            "options": options
        ]
        if jsonMode { body["format"] = "json" }

        let data = try await send(jsonBody: body, to: url,
                                  headers: ["Content-Type": "application/json"], provider: .ollama)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg  = json["message"] as? [String: Any],
              let text = msg["content"] as? String
        else { throw LLMError.invalidResponse }
        return stripReasoning(text)
    }

    // MARK: Anthropic

    private func anthropicMessages(
        system: String, user: String, config: LLMConfig,
        temperature: Double?, maxTokens: Int, purpose: LLMUsage.Purpose
    ) async throws -> String {
        guard let url = URL(string: "https://api.anthropic.com/v1/messages") else { throw LLMError.badURL }
        let sysValue: Any = system.count >= 1024
            ? [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]]
            : system
        var body: [String: Any] = [
            "model": config.effectiveModel,
            "max_tokens": max(maxTokens, 1),
            "system": sysValue,
            "messages": [["role": "user", "content": user]]
        ]
        if let temperature { body["temperature"] = temperature }

        let data = try await send(jsonBody: body, to: url, headers: [
            "Content-Type": "application/json",
            "x-api-key": config.apiKey,
            "anthropic-version": "2023-06-01"
        ], provider: .anthropic, purpose: purpose)
        guard let json    = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]]
        else { throw LLMError.invalidResponse }
        // Pick the first text block (a response may lead with a non-text block).
        let text = (content.first { ($0["type"] as? String) == "text" }?["text"] as? String)
            ?? (content.first?["text"] as? String)
        guard let text else { throw LLMError.invalidResponse }
        return stripReasoning(text)
    }

    // MARK: OpenAI-compatible (OpenAI · Gemini · Mistral · custom)

    /// The chat-completions endpoint for an OpenAI-compatible provider. Ollama and
    /// custom hosts use their base URL (Ollama serves the same shape under `/v1`).
    nonisolated static func openAIEndpoint(for config: LLMConfig) -> String {
        switch config.provider {
        case .openai:  "https://api.openai.com/v1/chat/completions"
        case .gemini:  "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        case .mistral: "https://api.mistral.ai/v1/chat/completions"
        default:       "\(config.baseURL)/v1/chat/completions"
        }
    }

    private func openAICompletions(
        system: String, user: String, config: LLMConfig,
        jsonMode: Bool, temperature: Double?, maxTokens: Int, purpose: LLMUsage.Purpose
    ) async throws -> String {
        guard let url = URLSafety.validateOutboundURL(Self.openAIEndpoint(for: config), allowPrivateLAN: true) else { throw LLMError.badURL }
        var body: [String: Any] = [
            "model": config.effectiveModel,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
        Self.applySampling(to: &body, model: config.effectiveModel, temperature: temperature, maxTokens: maxTokens)
        if jsonMode { body["response_format"] = ["type": "json_object"] }

        let data = try await send(jsonBody: body, to: url, headers: [
            "Content-Type": "application/json",
            "Authorization": "Bearer \(config.apiKey)"
        ], provider: config.provider, purpose: purpose)
        guard let json    = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let msg     = choices.first?["message"] as? [String: Any],
              let text    = Self.messageText(msg["content"])
        else { throw LLMError.invalidResponse }
        return stripReasoning(text)
    }

    /// The reply text of an OpenAI-shaped message. Usually a plain string, but
    /// reasoning models (Mistral's Magistral) return a list of chunks — a
    /// `thinking` chunk followed by `text` chunks. Only the text chunks count.
    nonisolated static func messageText(_ content: Any?) -> String? {
        if let s = content as? String { return s }
        guard let parts = content as? [[String: Any]] else { return nil }
        let texts = parts.compactMap { part -> String? in
            guard (part["type"] as? String ?? "text") == "text" else { return nil }
            return part["text"] as? String
        }
        return texts.isEmpty ? nil : texts.joined()
    }

    // MARK: Tool calling (OpenAI-compatible providers)

    /// One round of a tool-using chat. The caller runs any returned tool calls,
    /// appends their results as `.tool` messages and calls again. Uses the
    /// OpenAI chat shape, which Mistral, OpenAI, Gemini, Ollama (`/v1`) and most
    /// custom hosts speak; Anthropic's different shape is not wired up.
    public func chat(
        messages: [LLMChatMessage], tools: [LLMTool], config: LLMConfig,
        temperature: Double? = 0.3, maxTokens: Int = 1024, purpose: LLMUsage.Purpose = .chat
    ) async throws -> LLMChatReply {
        guard LLMConfigStore.isEnabled(for: purpose) else {
            throw LLMError.featureDisabled(LLMFeature.from(purpose: purpose)?.rawValue ?? purpose.rawValue)
        }
        try Self.checkBudget(provider: config.provider, purpose: purpose)
        guard config.provider != .anthropic && config.provider != .appleIntelligence else {
            throw LLMError.toolsUnsupported(config.provider.rawValue)
        }
        guard let url = URL(string: Self.openAIEndpoint(for: config)) else { throw LLMError.badURL }
        let body = Self.chatRequestBody(messages: messages, tools: tools, model: config.effectiveModel,
                                        temperature: temperature, maxTokens: maxTokens)
        var headers = ["Content-Type": "application/json"]
        if !config.apiKey.isEmpty { headers["Authorization"] = "Bearer \(config.apiKey)" }
        let data = try await send(jsonBody: body, to: url, headers: headers, provider: config.provider, purpose: purpose)
        return try Self.parseChatReply(data)
    }

    nonisolated static func chatRequestBody(
        messages: [LLMChatMessage], tools: [LLMTool], model: String,
        temperature: Double?, maxTokens: Int
    ) -> [String: Any] {
        let encoded: [[String: Any]] = messages.map { m in
            var out: [String: Any] = ["role": m.role.rawValue]
            switch m.role {
            case .assistant where !m.toolCalls.isEmpty:
                // Empty content next to tool calls goes as null — some providers
                // reject an empty string there.
                out["content"] = m.content.isEmpty ? NSNull() : m.content
                out["tool_calls"] = m.toolCalls.map { c in
                    ["id": c.id, "type": "function",
                     "function": ["name": c.name, "arguments": c.argumentsJSON]] as [String: Any]
                }
            case .tool:
                out["content"] = m.content
                out["tool_call_id"] = m.toolCallID ?? ""
            default:
                out["content"] = m.content
            }
            return out
        }
        var body: [String: Any] = ["model": model, "messages": encoded]
        if !tools.isEmpty {
            body["tools"] = tools.map(\.openAIDefinition)
            body["tool_choice"] = "auto"
        }
        applySampling(to: &body, model: model, temperature: temperature, maxTokens: maxTokens)
        return body
    }

    /// Output room for a reasoning model: thinking counts towards `max_tokens` (this is what the model writes,
    /// not the context it reads). Of 90 mixes the longest good answer was 22,913 tokens; the ones that went
    /// past that never finished, so more room only means waiting longer.
    static let reasoningMaxTokens = 24_000

    /// Temperature and output cap for an OpenAI-shaped request. Mistral's reasoning models steer with
    /// `reasoning_effort` instead and answer a `temperature` with HTTP 400.
    nonisolated static func applySampling(
        to body: inout [String: Any], model: String, temperature: Double?, maxTokens: Int
    ) {
        if let effort = ModelCatalog.reasoningEffort(model: model) {
            body["reasoning_effort"] = effort
            body["max_tokens"] = max(maxTokens, reasoningMaxTokens)
            return
        }
        if let temperature { body["temperature"] = temperature }
        if maxTokens > 0 { body["max_tokens"] = maxTokens }
    }

    /// Parse an OpenAI-shaped chat reply into text + tool calls. Arguments may
    /// arrive as a JSON string (OpenAI, Mistral) or as an object (some local
    /// servers); a missing call id gets a stable fallback so the reply can be
    /// echoed back.
    nonisolated static func parseChatReply(_ data: Data) throws -> LLMChatReply {
        guard let json    = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let msg     = choices.first?["message"] as? [String: Any]
        else { throw LLMError.invalidResponse }
        let rawCalls = msg["tool_calls"] as? [[String: Any]] ?? []
        let calls: [LLMToolCall] = rawCalls.enumerated().compactMap { index, raw in
            guard let fn = raw["function"] as? [String: Any],
                  let name = fn["name"] as? String, !name.isEmpty else { return nil }
            let args: String
            if let s = fn["arguments"] as? String {
                args = s
            } else if let obj = fn["arguments"],
                      JSONSerialization.isValidJSONObject(obj),
                      let d = try? JSONSerialization.data(withJSONObject: obj),
                      let s = String(data: d, encoding: .utf8) {
                args = s
            } else {
                args = "{}"
            }
            let id = (raw["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "call\(index)"
            return LLMToolCall(id: id, name: name, argumentsJSON: args)
        }
        let text = messageText(msg["content"]).map { Self.stripReasoning($0) } ?? ""
        guard !calls.isEmpty || !text.isEmpty else { throw LLMError.invalidResponse }
        return LLMChatReply(text: text, toolCalls: calls)
    }

    // MARK: Networking core (status-aware + bounded retry)

    /// Sends a JSON request and returns the raw body, translating HTTP status
    /// codes into typed `LLMError`s and retrying only *transient* failures
    /// (timeouts, dropped connections, 429, 5xx) with exponential backoff.
    /// 401/403/4xx fail fast — retrying a bad key just wastes the user's time.
    private func send(
        jsonBody: [String: Any], to url: URL, headers: [String: String], provider: LLMConfig.Provider,
        timeout requestedTimeout: TimeInterval? = nil, purpose: LLMUsage.Purpose = .other
    ) async throws -> Data {
        let isReasoning = jsonBody["reasoning_effort"] != nil
        let timeout = requestedTimeout ?? (provider == .ollama || isReasoning ? 180 : 60)
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)

        // A long generation that timed out once is retried once: three rounds of minutes help nobody.
        let maxAttempts = timeout > 60 ? 2 : 3
        var attempt = 0
        while true {
            attempt += 1
            do {
                let (data, resp) = try await session.data(for: req)
                let http = resp as? HTTPURLResponse
                let code = http?.statusCode ?? 0
                if (200...299).contains(code) {
                    if let usageLog, let tokens = LLMUsage.tokens(in: data) {
                        usageLog.write(kind: LLMUsage.logKind, record: LLMUsage.record(
                            vendor: ModelCatalog.vendor(provider: provider, url: url), model: jsonBody["model"] as? String ?? "",
                            purpose: purpose, tokens: tokens, limits: LLMUsage.limits(in: http)))
                    }
                    return data
                }

                let message = Self.extractAPIError(from: data)
                switch code {
                case 401, 403:
                    throw LLMError.unauthorized
                case 429:
                    guard attempt < maxAttempts else { throw LLMError.rateLimited }
                    let retryAfter = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                    try await backoff(attempt: attempt, retryAfter: retryAfter)
                case 500...599:
                    guard attempt < maxAttempts else { throw LLMError.serverError(code: code, message: message) }
                    try await backoff(attempt: attempt, retryAfter: nil)
                default:
                    throw LLMError.providerError(message ?? "HTTP \(code)")
                }
            } catch let urlError as URLError {
                guard Self.isTransient(urlError), attempt < maxAttempts else { throw LLMError.network(urlError) }
                try await backoff(attempt: attempt, retryAfter: nil)
            }
        }
    }

    private func backoff(attempt: Int, retryAfter: Double?) async throws {
        let seconds = retryAfter.map { min(max($0, 0), 10) } ?? (0.5 * pow(2, Double(attempt - 1)))
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Pull a human-readable error out of a provider body. OpenAI/Anthropic/Gemini
    /// nest it under `error.message`; Ollama uses a flat `{"error": "..."}`.
    static func extractAPIError(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (s?.isEmpty == false) ? s : nil
        }
        if let err = json["error"] as? [String: Any], let m = err["message"] as? String { return m }
        if let m = json["error"] as? String { return m }
        if let m = json["message"] as? String { return m }
        return nil
    }

    /// Only failures worth retrying — a missing host or refused connection is
    /// retried briefly in case Ollama is still warming up.
    static func isTransient(_ e: URLError) -> Bool {
        switch e.code {
        case .timedOut, .cannotConnectToHost, .cannotFindHost,
             .networkConnectionLost, .dnsLookupFailed, .secureConnectionFailed:
            return true
        default:
            return false
        }
    }

    // MARK: Helpers

    /// Strip leaked chain-of-thought from reasoning models: `<think>`,
    /// `<thinking>`, `<reasoning>` blocks (case-insensitive, multi-line),
    /// including an unterminated trailing tag that never closes.
    nonisolated static func stripReasoning(_ text: String) -> String {
        var s = text
        let patterns = [
            #"(?is)<think>.*?</think>\s*"#,
            #"(?is)<thinking>.*?</thinking>\s*"#,
            #"(?is)<reasoning>.*?</reasoning>\s*"#,
            #"(?is)<think>.*$"#,
            #"(?is)<thinking>.*$"#,
        ]
        for p in patterns {
            s = s.replacingOccurrences(of: p, with: "", options: .regularExpression)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func stripReasoning(_ text: String) -> String { Self.stripReasoning(text) }
}

// MARK: - Errors

public enum LLMError: LocalizedError {
    case badURL
    case invalidResponse
    case unauthorized
    case rateLimited
    case serverError(code: Int, message: String?)
    case providerError(String)
    case network(URLError)
    case toolsUnsupported(String)
    /// The model hit its output cap twice; the answer is incomplete.
    case truncated
    case featureDisabled(String)
    /// The monthly AI limit that the owner set is used up.
    case overBudget

    public var errorDescription: String? {
        switch self {
        case .overBudget:
            ServerText.say("De AI-limiet van deze maand is bereikt. Pas het bedrag aan bij Instellingen om door te gaan.",
                           "This month's AI limit is used up. Change the amount in Settings to continue.")
        case .featureDisabled(let name):
            "AI is uitgeschakeld voor deze functie (\(name)) in Instellingen."
        case .badURL:
            "Ongeldige LLM-URL — controleer de Base URL bij Instellingen → LLM."
        case .invalidResponse:
            "Onverwacht antwoord van de AI — controleer het gekozen model en de provider."
        case .unauthorized:
            "Ongeldige of ontbrekende API-sleutel — controleer deze bij Instellingen → LLM."
        case .rateLimited:
            "Te veel verzoeken naar de AI — wacht even en probeer het opnieuw."
        case .serverError(let code, let message):
            if let message, !message.isEmpty { "De AI-server gaf een fout (\(code)): \(message)" } else { "De AI-server is tijdelijk niet beschikbaar (fout \(code))." }
        case .providerError(let message):
            "De AI gaf een fout: \(message)"
        case .network(let e):
            LLMError.describe(e)
        case .truncated:
            "Het antwoord van de AI werd afgekapt — vraag minder nummers of kies een ander model."
        case .toolsUnsupported(let provider):
            "De chat-DJ werkt nog niet met \(provider) — kies Mistral, OpenAI, Gemini of Ollama bij Instellingen → LLM."
        }
    }

    /// Map a low-level networking failure to a Dutch sentence the user can act on.
    static func describe(_ e: URLError) -> String {
        switch e.code {
        case .notConnectedToInternet:
            return "Geen internetverbinding."
        case .timedOut:
            return "De AI reageerde niet op tijd — is het model geladen en de server bereikbaar?"
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return "Kan de AI-server niet bereiken — controleer de Base URL en of de server draait."
        default:
            return "Netwerkfout bij de AI: \(e.localizedDescription)"
        }
    }
}
