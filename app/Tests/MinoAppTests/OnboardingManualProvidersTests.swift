import MinoCore
import Testing
@testable import MinoApp

/// Regression (#759): onboarding's list of services to set up by hand was its own
/// hard-coded copy and left out DeepSeek, so a built-in key provider could not
/// be set up there and its key and model fields never showed.

@MainActor
@Test func everyKeyProviderCanBeConfiguredManuallyInOnboarding() {
    let offered = Set(OnboardingView.manualProviders.map(\.value))
    for provider in BrainLaunch.providers where provider.keyAccount != nil {
        #expect(offered.contains(provider.name), "\(provider.name) is missing from Choose an AI model")
    }
}

@MainActor
@Test func choosingAModelByHandOffersDeepSeek() {
    #expect(OnboardingView.manualProviders.contains { $0.value == "DeepSeek" && $0.title == "DeepSeek" })
}

@MainActor
@Test func everyManualChoiceIsAKnownProvider() {
    let known = Set(BrainLaunch.providers.map(\.name))
    for choice in OnboardingView.manualProviders {
        #expect(known.contains(choice.value), "\(choice.value) is not in BrainLaunch.providers")
    }
}
