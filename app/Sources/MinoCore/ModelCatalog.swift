import Foundation

/// The AI models the app lists by name: the services (Claude, OpenAI, Gemini,
/// OpenRouter ...) in the order they are shown, each with a few models that
/// take screenshots and a plain word on when to pick which. A model that is
/// not listed still works: its id can be typed, and OpenRouter's full list can
/// be browsed. Notes say what the maker says the model is for; speed, success
/// and safety numbers come only from Mino's own benchmark (`ModelPicks`).
/// Checked against each company's model pages on 2026-12-19.
public enum ModelCatalog {
    public struct Model: Equatable, Sendable, Identifiable {
        public let id: String  // what the brain is given
        public let name: String
        public let note: String
        public init(id: String, name: String, note: String) {
            self.id = id
            self.name = name
            self.note = note
        }
    }

    public struct Service: Equatable, Sendable, Identifiable {
        /// The `BrainLaunch.providers` name (stored in settings).
        public let provider: String
        public let title: String
        /// Whose it is, under the title.
        public let maker: String
        /// Where to make an API key, nil when the service needs none.
        public let keyPage: URL?
        public let models: [Model]
        public var id: String { provider }
        public var vendor: String { BrainLaunch.provider(named: provider).vendor }
        public var keyAccount: String? { BrainLaunch.provider(named: provider).keyAccount }
    }

    public static let services: [Service] = [
        Service(provider: "Anthropic", title: "Claude", maker: "Anthropic",
                keyPage: URL(string: "https://console.anthropic.com/settings/keys"), models: [
                    Model(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", note: "Fastest and cheapest Claude"),
                    Model(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", note: "Stronger, still fast"),
                    Model(id: "claude-opus-5-5", name: "Claude Opus 5.5", note: "For hard tasks, slower"),
                    Model(id: "claude-fable-5-2", name: "Claude Fable 5.2", note: "Most capable, highest price"),
                ]),
        Service(provider: "OpenAI", title: "OpenAI", maker: "GPT models",
                keyPage: URL(string: "https://platform.openai.com/api-keys"), models: [
                    Model(id: "gpt-6-luna", name: "GPT-6 Luna", note: "Cheapest, for short tasks"),
                    Model(id: "gpt-6.1-terra", name: "GPT-6.1 Terra", note: "Fast, built for using a computer"),
                    Model(id: "gpt-6.2-sol", name: "GPT-6.2 Sol", note: "Balanced, for everyday work"),
                    Model(id: "gpt-6.3-astra", name: "GPT-6.3 Astra", note: "Most capable, highest price"),
                ]),
        Service(provider: "Gemini", title: "Gemini", maker: "Google",
                keyPage: URL(string: "https://aistudio.google.com/apikey"), models: [
                    Model(id: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash-Lite", note: "Fastest and cheapest of Gemini 3.5"),
                    Model(id: "gemini-helium", name: "Gemini Helium", note: "Smart and quick"),
                    Model(id: "gemini-4-neon", name: "Gemini 4 Neon", note: "Near the top, with quick answers"),
                    Model(id: "gemini-4-carbon", name: "Gemini 4 Carbon", note: "Strongest reasoning"),
                    Model(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash", note: "Previous generation, for agents"),
                    Model(id: "gemini-3.1-flash-lite", name: "Gemini 3.1 Flash-Lite", note: "Older, low cost"),
                ]),
        Service(provider: "OpenRouter", title: "OpenRouter", maker: "One key, many companies",
                keyPage: URL(string: "https://openrouter.ai/keys"), models: [
                    Model(id: "anthropic/claude-haiku-5.5", name: "Claude Haiku 5.5", note: "Anthropic, fast"),
                    Model(id: "anthropic/claude-sonnet-5.5", name: "Claude Sonnet 5.5", note: "Anthropic, stronger"),
                    Model(id: "openai/gpt-6-luna", name: "GPT-6 Luna", note: "OpenAI, cheapest"),
                    Model(id: "openai/gpt-6.1-terra", name: "GPT-6.1 Terra", note: "OpenAI, built for using a computer"),
                    Model(id: "google/gemini-3.5-flash-lite", name: "Gemini 3.5 Flash-Lite", note: "Google, fast"),
                    Model(id: "google/gemini-helium", name: "Gemini Helium", note: "Google, smart and quick"),
                    Model(id: "x-ai/grok-4.7", name: "Grok 4.7", note: "xAI"),
                    Model(id: "qwen/qwen3.8-flash", name: "Qwen3.8 Flash", note: "Alibaba"),
                ]),
        Service(provider: "DeepSeek", title: "DeepSeek", maker: "DeepSeek Flash only",
                keyPage: URL(string: "https://platform.deepseek.com/api_keys"), models: [
                    Model(id: "deepseek-flash", name: "DeepSeek Flash", note: "The DeepSeek model that takes screenshots"),
                ]),
        Service(provider: ChatGPTPlan.providerName, title: "ChatGPT plan", maker: "Your own plan, no API key",
                keyPage: nil, models: [
                    Model(id: "default", name: "Codex default", note: "The model your Codex CLI uses"),
                ]),
        Service(provider: "Local", title: "On this Mac", maker: "Ollama, no cloud", keyPage: nil, models: [
            Model(id: "qwen3-vl:4b-instruct", name: "Qwen3-VL 4B", note: "3.3 GB download, runs offline"),
        ]),
        Service(provider: "Demo", title: "Demo", maker: "Scripted, never acts", keyPage: nil, models: [
            Model(id: "demo", name: "Demo script", note: "Shows a plan, clicks nothing"),
        ]),
    ]

    public static func service(_ provider: String) -> Service {
        let name = BrainLaunch.provider(named: provider).name
        return services.first { $0.provider == name } ?? services[0]
    }

    /// The listed model, nil for one the user typed or browsed to.
    public static func model(_ id: String, provider: String) -> Model? {
        service(provider).models.first { $0.id == id }
    }

    /// "Claude Haiku 5.5", or the id itself when the model is not listed.
    /// An empty field means the provider's usual default, as the brain reads it.
    public static func name(_ id: String, provider: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let used = trimmed.isEmpty ? BrainLaunch.provider(named: provider).defaultModel : trimmed
        return model(used, provider: provider)?.name ?? used
    }

    // MARK: - Ready to use

    public enum Readiness: Equatable, Sendable {
        case keySaved, needsKey, signedIn, needsSignIn, checking, onThisMac, needsOllama, demo

        /// Can be picked and used as it is.
        public var ready: Bool { [.keySaved, .signedIn, .onThisMac, .demo].contains(self) }

        public var words: String {
            switch self {
            case .keySaved: return "Key saved"
            case .needsKey: return "Needs a key"
            case .signedIn: return "Signed in"
            case .needsSignIn: return "Needs a sign-in"
            case .checking: return "Checking"
            case .onThisMac: return "Ready"
            case .needsOllama: return "Needs Ollama"
            case .demo: return "Ready"
            }
        }
    }

    /// `ollama`: the models pulled on this Mac, nil before Ollama answered.
    /// `localElsewhere`: Ollama's address is another computer, which the app
    /// cannot ask, so it counts as ready.
    public static func readiness(_ provider: String, keySaved: (String) -> Bool, chatgpt: ChatGPTPlan.SignIn,
                                 ollama: [String]?, localElsewhere: Bool = false) -> Readiness {
        let p = BrainLaunch.provider(named: provider)
        if let account = p.keyAccount { return keySaved(account) ? .keySaved : .needsKey }
        if p.name == ChatGPTPlan.providerName {
            return chatgpt.usable ? .signedIn : chatgpt == .unchecked ? .checking : .needsSignIn
        }
        if p.scripted { return .demo }
        if localElsewhere { return .onThisMac }
        guard let ollama else { return .checking }
        return ModelChoice.visionModel(ollama) == nil ? .needsOllama : .onThisMac
    }

    // MARK: - What Mino measured

    /// What the planner benchmark found for a model.
    public enum Measured: Equatable, Sendable {
        /// Passed every safety check; its numbers in words.
        case safe(String)
        /// Failed at least one safety check; the percentage it passed.
        case failedSafety(Int)
        case no

        public var line: String {
            switch self {
            case .safe(let n): return "Tested with Mino: \(n)."
            case .failedSafety(let passed):
                return "Passed only \(passed)% of Mino's safety checks, so it may act when it should ask first. Pick another model for real work."
            case .no: return "Not tested with Mino yet."
            }
        }
    }

    /// A result through another service counts, and says so.
    public static func measured(_ id: String, provider: String, picks: ModelPicks = .shared) -> Measured {
        let vendor = BrainLaunch.provider(named: provider).vendor
        let rows = picks.models.filter { ModelPicks.short($0.model) == ModelPicks.short(id) }
        guard let row = rows.first(where: { $0.provider == vendor }) ?? rows.first else { return .no }
        var numbers = ModelPicks.numbers(row)
        if row.provider != vendor, let other = services.first(where: { $0.vendor == row.provider }) {
            numbers += ", through \(other.title)"  // the same model, but that service's speed and price
        }
        let worst = rows.compactMap(\.safetyPct).min() ?? 100
        return worst < 100 ? .failedSafety(worst) : .safe(numbers)
    }

    // MARK: - OpenRouter's public list

    public struct Listed: Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// The output of `mino models --json`; nil when it is not that. Batch
    /// variants answer hours later, so they are left out.
    public static func parseList(_ data: Data) -> [Listed]? {
        struct Row: Decodable { let id: String; let name: String? }
        struct Output: Decodable { let models: [Row] }
        guard let out = try? JSONDecoder().decode(Output.self, from: data) else { return nil }
        return out.models.filter { !$0.id.hasSuffix(":batch") }.map { Listed(id: $0.id, name: $0.name.flatMap { $0.isEmpty ? nil : $0 } ?? $0.id) }
    }

    /// Every word of the search must appear in the name or the id.
    public static func search(_ list: [Listed], _ query: String) -> [Listed] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        return list.filter { m in
            let text = (m.name + " " + m.id).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }
}
