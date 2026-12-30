import Foundation

/// Cloud LLM pricing & metadata catalog (port of `mediasage-roon/model_catalog.yaml`).
public enum ModelCatalog {

    public struct Entry: Sendable, Codable, Identifiable {
        public var id: String { model }
        public let provider: String
        public let model: String
        public let label: String
        public let context: Int
        public let inputCostPerMillion: Double
        public let outputCostPerMillion: Double
        public let longContextThreshold: Int?
        public let longInputCostPerMillion: Double?
        public let longOutputCostPerMillion: Double?
        public let legacy: Bool
        /// `reasoning_effort` to send; nil for models that take a temperature.
        public var effort: String?
        /// Price of input that the provider still had from an earlier call; nil when that isn't known.
        public var cachedInputCostPerMillion: Double?

        /// `promptTokens` includes `cachedTokens`.
        public func estimatedCost(promptTokens: Int, completionTokens: Int, cachedTokens: Int = 0) -> Double {
            let isLong = (longContextThreshold.map { promptTokens > $0 }) ?? false
            let inRate = isLong ? (longInputCostPerMillion ?? inputCostPerMillion) : inputCostPerMillion
            let outRate = isLong ? (longOutputCostPerMillion ?? outputCostPerMillion) : outputCostPerMillion
            let cached = min(max(cachedTokens, 0), promptTokens)
            let cachedRate = isLong ? inRate : (cachedInputCostPerMillion ?? inRate)
            return (Double(promptTokens - cached) * inRate + Double(cached) * cachedRate + Double(completionTokens) * outRate) / 1_000_000.0
        }
    }

    public static let entries: [Entry] = [
        // Apple Intelligence (on-device, free)
        Entry(provider: "apple intelligence", model: "on-device", label: "Apple Intelligence (On-Device)", context: 4_096,
              inputCostPerMillion: 0.0, outputCostPerMillion: 0.0, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false),
        // Anthropic
        Entry(provider: "anthropic", model: "claude-opus-5-5", label: "Claude Opus 5.5", context: 1_000_000,
              inputCostPerMillion: 4.00, outputCostPerMillion: 20.00, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false),
        Entry(provider: "anthropic", model: "claude-sonnet-5-5", label: "Claude Sonnet 5.5", context: 1_000_000,
              inputCostPerMillion: 2.00, outputCostPerMillion: 10.00, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false),
        Entry(provider: "anthropic", model: "claude-haiku-5-5", label: "Claude Haiku 5.5", context: 1_000_000,
              inputCostPerMillion: 0.10, outputCostPerMillion: 0.50, longContextThreshold: 100_000, longInputCostPerMillion: 0.50, longOutputCostPerMillion: 2.50, legacy: false),
        Entry(provider: "anthropic", model: "claude-sonnet-4-5", label: "Claude Sonnet 4.5", context: 200_000,
              inputCostPerMillion: 3.00, outputCostPerMillion: 15.00, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: true),
        // OpenAI
        Entry(provider: "openai", model: "gpt-6.1-sol", label: "GPT-6.1 Sol", context: 1_050_000,
              inputCostPerMillion: 2.00, outputCostPerMillion: 10.00, longContextThreshold: 272_000, longInputCostPerMillion: 4.00, longOutputCostPerMillion: 15.00, legacy: false),
        Entry(provider: "openai", model: "gpt-6-luna", label: "GPT-6 Luna", context: 1_050_000,
              inputCostPerMillion: 0.10, outputCostPerMillion: 0.50, longContextThreshold: 272_000, longInputCostPerMillion: 0.20, longOutputCostPerMillion: 0.75, legacy: false),
        Entry(provider: "openai", model: "gpt-6-astra", label: "GPT-6 Astra", context: 1_050_000,
              inputCostPerMillion: 10.00, outputCostPerMillion: 50.00, longContextThreshold: 272_000, longInputCostPerMillion: 20.00, longOutputCostPerMillion: 75.00, legacy: false),
        // Gemini
        Entry(provider: "gemini", model: "gemini-3.8-flash", label: "Gemini 3.8 Flash", context: 1_000_000,
              inputCostPerMillion: 0.75, outputCostPerMillion: 3.75, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false),
        Entry(provider: "gemini", model: "gemini-3.5-flash", label: "Gemini 3.5 Flash", context: 1_000_000,
              inputCostPerMillion: 1.50, outputCostPerMillion: 9.00, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false),
        Entry(provider: "gemini", model: "gemini-3.5-flash-lite", label: "Gemini 3.5 Flash-Lite", context: 1_000_000,
              inputCostPerMillion: 0.30, outputCostPerMillion: 2.50, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false),
        // Mistral — prices and dates from docs.mistral.ai/models, checked 2026-12-26
        Entry(provider: "mistral", model: "mistral-large-latest", label: "Mistral Large 4", context: 1_000_000,
              inputCostPerMillion: 0.70, outputCostPerMillion: 2.10, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false, effort: "low", cachedInputCostPerMillion: 0.07),
        Entry(provider: "mistral", model: "mistral-5-flash", label: "Mistral 5 Flash", context: 1_000_000,
              inputCostPerMillion: 0.21, outputCostPerMillion: 0.60, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false, effort: "low", cachedInputCostPerMillion: 0.025),
        Entry(provider: "mistral", model: "mistral-5-nano", label: "Mistral 5 Nano", context: 1_000_000,
              inputCostPerMillion: 0.105, outputCostPerMillion: 0.30, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false, effort: "low", cachedInputCostPerMillion: 0.0125),
        Entry(provider: "mistral", model: "zai-glm-5-3-flash", label: "GLM 5.3 Flash (Z.ai)", context: 1_000_000,
              inputCostPerMillion: 0.15, outputCostPerMillion: 0.50, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false, effort: "low", cachedInputCostPerMillion: 0.03),
        Entry(provider: "mistral", model: "deepseek-v4-1-flash-1017", label: "DeepSeek V4.1 Flash", context: 1_000_000,
              inputCostPerMillion: 0.30, outputCostPerMillion: 1.20, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false, effort: "low", cachedInputCostPerMillion: 0.007),
        Entry(provider: "mistral", model: "mistral-small-latest", label: "Mistral Small 4", context: 256_000,
              inputCostPerMillion: 0.15, outputCostPerMillion: 0.60, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false),
        // Deprecated since 2026-10-31, gone on 2027-04-30; Mistral names Large 4 as the replacement.
        Entry(provider: "mistral", model: "mistral-medium-latest", label: "Mistral Medium 3.5", context: 256_000,
              inputCostPerMillion: 1.50, outputCostPerMillion: 7.50, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: true, cachedInputCostPerMillion: 0.15),
    ]

    static func entry(vendor: String, model: String) -> Entry? {
        entries.first { $0.provider == vendor && $0.model == model }
    }

    /// Cost for the configured connection. A "Custom" base URL that points at a known vendor
    /// (`https://api.mistral.ai`) is billed by that vendor, so it is priced like it.
    public static func estimateCost(config: LLMConfig, promptTokens: Int, completionTokens: Int, cachedTokens: Int = 0) -> Double {
        entry(vendor: vendor(of: config), model: config.effectiveModel)?
            .estimatedCost(promptTokens: promptTokens, completionTokens: completionTokens, cachedTokens: cachedTokens) ?? 0
    }

    static func vendor(of config: LLMConfig) -> String {
        vendor(provider: config.provider, url: URL(string: config.baseURL))
    }

    static func vendor(provider: LLMConfig.Provider, url: URL?) -> String {
        guard provider == .custom, let host = url?.host()?.lowercased() else { return provider.rawValue.lowercased() }
        let known = ["mistral.ai": "mistral", "openai.com": "openai", "googleapis.com": "gemini"]
        return known.first { host == $0.key || host.hasSuffix("." + $0.key) }?.value ?? "custom"
    }

    /// The model to ask when `config`'s model thinks without end; nil when there is no need or no known choice.
    static func withoutReasoning(_ config: LLMConfig) -> String? {
        guard reasoningEffort(model: config.effectiveModel) != nil, vendor(of: config) == "mistral" else { return nil }
        return "mistral-small-latest"
    }

    static func reasoningEffort(model: String) -> String? {
        entries.first { $0.model == model }?.effort
    }

    public static func groupedByProvider() -> [String: [Entry]] {
        Dictionary(grouping: entries, by: \.provider)
    }
}
