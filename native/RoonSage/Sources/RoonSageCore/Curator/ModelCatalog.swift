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

        public func estimatedCost(promptTokens: Int, completionTokens: Int) -> Double {
            let isLong = (longContextThreshold.map { promptTokens > $0 }) ?? false
            let inRate = isLong ? (longInputCostPerMillion ?? inputCostPerMillion) : inputCostPerMillion
            let outRate = isLong ? (longOutputCostPerMillion ?? outputCostPerMillion) : outputCostPerMillion
            return (Double(promptTokens) * inRate + Double(completionTokens) * outRate) / 1_000_000.0
        }
    }

    public static let entries: [Entry] = [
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
        // Mistral
        Entry(provider: "mistral", model: "mistral-5-flash", label: "Mistral 5 Flash", context: 1_000_000,
              inputCostPerMillion: 0.21, outputCostPerMillion: 0.60, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false, effort: "low"),
        Entry(provider: "mistral", model: "mistral-medium-latest", label: "Mistral Medium", context: 128_000,
              inputCostPerMillion: 0.40, outputCostPerMillion: 2.00, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false),
        Entry(provider: "mistral", model: "mistral-large-latest", label: "Mistral Large", context: 256_000,
              inputCostPerMillion: 0.50, outputCostPerMillion: 1.50, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false),
        Entry(provider: "mistral", model: "mistral-small-latest", label: "Mistral Small", context: 128_000,
              inputCostPerMillion: 0.10, outputCostPerMillion: 0.30, longContextThreshold: nil, longInputCostPerMillion: nil, longOutputCostPerMillion: nil, legacy: false),
    ]

    public static func estimateCost(provider: String, model: String, promptTokens: Int, completionTokens: Int) -> Double {
        let vendor = provider.lowercased()
        if vendor == "ollama" || vendor == "custom" { return 0 }
        if let entry = entries.first(where: { $0.provider == vendor && $0.model == model }) {
            return entry.estimatedCost(promptTokens: promptTokens, completionTokens: completionTokens)
        }
        return 0
    }

    /// Cost for the configured connection. A "Custom" base URL that points at a known vendor
    /// (`https://api.mistral.ai`) is billed by that vendor, so it is priced like it.
    public static func estimateCost(config: LLMConfig, promptTokens: Int, completionTokens: Int) -> Double {
        estimateCost(provider: vendor(of: config), model: config.effectiveModel,
                     promptTokens: promptTokens, completionTokens: completionTokens)
    }

    static func vendor(of config: LLMConfig) -> String {
        guard config.provider == .custom, let host = URL(string: config.baseURL)?.host()?.lowercased() else {
            return config.provider.rawValue.lowercased()
        }
        let known = ["mistral.ai": "mistral", "openai.com": "openai", "googleapis.com": "gemini"]
        return known.first { host == $0.key || host.hasSuffix("." + $0.key) }?.value ?? "custom"
    }

    static func reasoningEffort(model: String) -> String? {
        entries.first { $0.model == model }?.effort
    }

    public static func groupedByProvider() -> [String: [Entry]] {
        Dictionary(grouping: entries, by: \.provider)
    }
}
