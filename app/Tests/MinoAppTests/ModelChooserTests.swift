import Foundation
import MinoCore
import Testing
@testable import MinoApp

/// Choosing an AI model in Settings, in the popover and in setup.
@MainActor
private func chooserState(_ name: String, keys: Set<String>) throws -> AppState {
    let suite = "ai.mino.app.model-chooser-tests.\(name)"
    let store = try #require(UserDefaults(suiteName: suite))
    store.removePersistentDomain(forName: suite)
    let s = AppState(store: store)
    s.keyIsSaved = keys.contains
    s.chatgptSignIn = .missing
    s.ollamaModels = []
    s.listOllamaModels = { $0([]) }
    s.brainIsRunning = { false }
    s.provider = "OpenRouter"
    s.model = "anthropic/claude-haiku-5.5"
    return s
}

@MainActor
@Test func aPickedModelIsUsedOnceAndRememberedForItsService() throws {
    let s = try chooserState("remember", keys: ["OPENROUTER_API_KEY", "GEMINI_API_KEY"])
    var applied = 0
    s.applyBrainSettings = { applied += 1 }

    s.switchModel("Gemini", model: " gemini-helium ")
    #expect(s.provider == "Gemini" && s.model == "gemini-helium")
    #expect(s.providerSpec == "gemini:gemini-helium")
    #expect(applied == 1, "one restart for provider and model together")
    s.switchModel("Gemini", model: "gemini-helium")
    #expect(applied == 1, "the same model again restarts nothing")
    s.switchModel("Gemini", model: "  ")
    #expect(s.model == "gemini-helium" && applied == 1)

    s.switchModel("OpenRouter")
    #expect(s.model == ModelChoice.preselectedModel(provider: "OpenRouter"))
    s.switchModel("Gemini")
    #expect(s.model == "gemini-helium", "going back keeps the choice")
    #expect(!s.providerPickedForMe)
}

@MainActor
@Test func aServiceWithoutAKeyIsOnlyOpenedNotUsed() throws {
    let s = try chooserState("browse", keys: ["OPENROUTER_API_KEY"])
    var browsing: String?
    var applied = 0
    s.applyBrainSettings = { applied += 1 }
    let chooser = ModelChooser(state: s, browsing: .init(get: { browsing }, set: { browsing = $0 }))

    chooser.open(ModelCatalog.service("Anthropic"))
    #expect(browsing == "Anthropic")
    #expect(s.provider == "OpenRouter" && applied == 0, "a working setup keeps working")

    // A model picked there waits for the key.
    ModelChooser(state: s, browsing: .init(get: { browsing }, set: { browsing = $0 })).pick("claude-sonnet-5-5")
    #expect(s.provider == "OpenRouter" && s.model(for: "Anthropic") == "claude-sonnet-5-5")

    // The key is saved: the service is used, on that model.
    s.keyIsSaved = { _ in true }
    s.keySaved(provider: "Anthropic")
    #expect(s.provider == "Anthropic" && s.model == "claude-sonnet-5-5")
    #expect(applied == 1)

    chooser.open(ModelCatalog.service("OpenAI"))  // ready now: used at once
    #expect(browsing == nil && s.provider == "OpenAI")
}

@MainActor
@Test func aNewCompanyIsAskedAboutBeforeAnythingGoesThere() throws {
    let s = try chooserState("consent", keys: ["OPENROUTER_API_KEY", "GEMINI_API_KEY"])
    s.onboarded = true
    s.applyBrainSettings = {}
    s.ensureBrain = { _, _ in Issue.record("no brain may start before the user agrees") }
    s.consent = Disclosure.Consent(accepted: Set(s.recipients(includeLive: false)))
    #expect(s.disclosureAccepted)

    s.switchModel("Gemini", model: "gemini-helium")
    #expect(!s.disclosureAccepted && s.needsDisclosure)
    #expect(s.session == nil && s.status == .off)
}

@MainActor
@Test func ollamaStartsOnAModelThatIsReallyPulled() throws {
    let s = try chooserState("ollama", keys: [])
    #expect(s.readiness("Local") == .needsOllama)
    s.listOllamaModels = { $0(["llama3:8b", "gemma3:4b"]) }
    s.refreshReadiness()
    #expect(s.ollamaModels == ["gemma3:4b"], "only the ones that can see the screen")
    #expect(s.readiness("Local") == .onThisMac)
    #expect(s.startingModel(provider: "Local") == "gemma3:4b")
}

@MainActor
@Test func aPastedKeyIsCheckedWithItsOwnCompany() async throws {
    let s = try chooserState("key", keys: [])
    var asked: URLRequest?
    s.sendKeyCheck = { asked = $0; return 401 }
    #expect(await s.checkKey(provider: "OpenAI", key: "not-a-key") == .refused)
    #expect(asked?.url?.path.hasSuffix("/models") == true)
    s.sendKeyCheck = { _ in 200 }
    #expect(await s.checkKey(provider: "OpenAI", key: "not-a-key") == .valid)
}

@MainActor
@Test func talkingStartsEarlyUnlessTurnedOff() throws {
    let s = try chooserState("early", keys: [])
    #expect(s.earlySpeech && s.brainArguments.contains("--early-speech"))
    s.earlySpeech = false
    #expect(!s.brainArguments.contains("--early-speech"))
    #expect(!AppState(store: s.defaults).earlySpeech, "kept for the next launch")
}

@MainActor
@Test func setupShowsTheServicesUnlessAnAccountAlreadyWorks() {
    let s = onboardingState()
    #expect(!OnboardingView(state: s).showManual, "a ChatGPT sign-in comes first")
    // A Claude sign-in cannot be used by other apps, so the services stay open.
    s.agentAccounts = [.codex: .missing, .claude: .signedIn, .antigravity: .missing]
    #expect(OnboardingView(state: s).showManual)
}

@MainActor
@Test func openRoutersListComesFromTheBrainsCommand() async throws {
    let list = OpenRouterModels()
    var asked: [String] = []
    list.tool = { asked = $0; return ("/bin/echo", [#"{"models": [{"id": "a/b", "name": "B"}]}"#]) }
    list.load()
    for _ in 0..<200 where list.phase == .loading { try await Task.sleep(for: .milliseconds(10)) }
    #expect(list.phase == .loaded([.init(id: "a/b", name: "B")]))
    #expect(asked.contains("--vision") && asked.contains("--tools") && asked.contains("--json"))
    list.tool = { _ in ("/usr/bin/false", []) }
    list.load()
    for _ in 0..<200 where list.phase == .loading { try await Task.sleep(for: .milliseconds(10)) }
    #expect(list.phase == .failed)
}
