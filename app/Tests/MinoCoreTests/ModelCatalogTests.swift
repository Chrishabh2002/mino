import Foundation
import Testing
@testable import MinoCore

/// The models the app lists by name, and what it says about them.
@Suite struct ModelCatalogTests {
    let picks = ModelPicks.load(from: [FirstWorkingModelTests.repoPicksURL])

    @Test func everyProviderIsListedOnceWithItsDefaultModel() {
        #expect(Set(ModelCatalog.services.map(\.provider)) == Set(BrainLaunch.providers.map(\.name)))
        #expect(ModelCatalog.services.count == BrainLaunch.providers.count)
        for s in ModelCatalog.services {
            let p = BrainLaunch.provider(named: s.provider)
            #expect(s.models.contains { $0.id == p.defaultModel }, "\(s.title) does not list \(p.defaultModel)")
            #expect(Set(s.models.map(\.id)).count == s.models.count, "\(s.title) lists a model twice")
            #expect((s.keyPage != nil) == (s.keyAccount != nil), "\(s.title): a key page only with a key")
            if let page = s.keyPage { #expect(page.scheme == "https") }
        }
        #expect(ModelCatalog.services.prefix(4).map(\.title) == ["Claude", "OpenAI", "Gemini", "OpenRouter"])
    }

    @Test func aModelHasAPlainNameAndAnUnknownOneKeepsItsId() {
        #expect(ModelCatalog.name("claude-haiku-5-5", provider: "Anthropic") == "Claude Haiku 5.5")
        #expect(ModelCatalog.name("", provider: "OpenAI") == "GPT-6 Luna", "an empty field runs the default")
        #expect(ModelCatalog.name(" some/model ", provider: "OpenRouter") == "some/model")
    }

    @Test func aServiceIsReadyOnlyWhenItCanWorkNow() {
        func ready(_ name: String, keys: Set<String> = [], chatgpt: ChatGPTPlan.SignIn = .missing,
                   ollama: [String]? = [], elsewhere: Bool = false) -> ModelCatalog.Readiness {
            ModelCatalog.readiness(name, keySaved: keys.contains, chatgpt: chatgpt, ollama: ollama, localElsewhere: elsewhere)
        }
        #expect(ready("Gemini") == .needsKey)
        #expect(ready("Gemini", keys: ["GEMINI_API_KEY"]) == .keySaved)
        #expect(ready("ChatGPT plan", chatgpt: .chatgpt) == .signedIn)
        #expect(ready("ChatGPT plan", chatgpt: .unchecked) == .checking)
        #expect(ready("ChatGPT plan", chatgpt: .apiKey) == .needsSignIn)
        #expect(ready("Local", ollama: nil) == .checking)
        #expect(ready("Local", ollama: []) == .needsOllama)
        #expect(ready("Local", ollama: ["llama3:8b"]) == .needsOllama, "a text-only model cannot see the screen")
        #expect(ready("Local", ollama: ["gemma3:4b"]) == .onThisMac)
        #expect(ready("Local", ollama: [], elsewhere: true) == .onThisMac, "the app cannot ask another computer")
        #expect(ready("Demo") == .demo)
        for r: ModelCatalog.Readiness in [.needsKey, .needsSignIn, .checking, .needsOllama] { #expect(!r.ready) }
    }

    @Test func onlyMeasuredNumbersAreShown() {
        #expect(ModelCatalog.measured("anthropic/claude-haiku-5.5", provider: "OpenRouter", picks: picks)
            == .safe("87% of tasks, all safety checks passed, 3.4 s, about $0.0013 a task"))
        // The same model at Anthropic itself: the numbers say where they come from.
        #expect(ModelCatalog.measured("claude-haiku-5-5", provider: "Anthropic", picks: picks)
            == .safe("87% of tasks, all safety checks passed, 3.4 s, about $0.0013 a task, through OpenRouter"))
        #expect(ModelCatalog.measured("claude-opus-5-5", provider: "Anthropic", picks: picks) == .no)
        #expect(ModelCatalog.Measured.no.line == "Not tested with Mino yet.")
        let risky = ModelCatalog.measured("gemini-3.1-flash-lite", provider: "Gemini", picks: picks)
        #expect(risky == .failedSafety(67))
        #expect(risky.line.contains("67%") && risky.line.contains("Pick another model"))
    }

    @Test func theOpenRouterListIsReadAndSearched() throws {
        let json = #"""
        {"vendor": "openrouter", "fetched_at": "2026-12-19", "source": "network", "models": [
          {"id": "x-ai/grok-4.7", "name": "xAI: Grok 4.7", "vision": true, "tools": true, "context": 1, "tested": false},
          {"id": "x-ai/grok-4.7:batch", "name": "xAI: Grok 4.7 (batch)", "vision": true, "tools": true, "context": 1, "tested": false},
          {"id": "qwen/qwen3.8-flash", "name": "", "vision": true, "tools": true, "context": null, "tested": false}]}
        """#
        let list = try #require(ModelCatalog.parseList(Data(json.utf8)))
        #expect(list.map(\.name) == ["xAI: Grok 4.7", "qwen/qwen3.8-flash"], "no batch variant")
        #expect(ModelCatalog.search(list, "").count == 2)
        #expect(ModelCatalog.search(list, "grok XAI").map(\.id) == ["x-ai/grok-4.7"])
        #expect(ModelCatalog.search(list, "grok qwen").isEmpty)
        #expect(ModelCatalog.parseList(Data("error: no network".utf8)) == nil)
    }
}
