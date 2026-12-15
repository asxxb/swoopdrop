import Testing
@testable import SwoopdropCore

/// Regression: an install left on the Demo model planned and never acted, with
/// one small line to say so.
@Suite struct ModelChoiceTests {
    let noKeys: (String) -> Bool = { _ in false }

    @Test func demoSaysPlainlyThatItNeverActs() {
        #expect(ModelChoice.demoNotice.contains("Demo model"))
        #expect(ModelChoice.demoNotice.contains("never clicks or types"))
        #expect(ModelChoice.needsRealModel(provider: "Demo", keySaved: { _ in true }))
    }

    @Test func demoWithNoKeyPointsAtSettings() {
        let offer = ModelChoice.offer(provider: "Demo", keySaved: noKeys)
        #expect(offer != nil)
        #expect(offer?.provider == nil)
        #expect(offer?.title == "Pick a real model")
        #expect(offer?.note.contains("never clicks or types") == true)
    }

    @Test func demoWithASavedKeyOffersThatProvider() {
        let offer = ModelChoice.offer(provider: "Demo", keySaved: { $0 == "OPENAI_COMPATIBLE_API_KEY" })
        #expect(offer?.provider == "OpenAI-compatible")
        #expect(offer?.title == "Use OpenAI-compatible")
    }

    @Test func missingKeyPointsAtSettings() {
        let offer = ModelChoice.offer(provider: "OpenAI-compatible", keySaved: noKeys)
        #expect(offer != nil)
        #expect(offer?.provider == nil)
        #expect(offer?.note.contains("Settings > Models") == true)
    }

    @Test func aWorkingModelGetsNoOffer() {
        #expect(ModelChoice.offer(provider: "OpenAI-compatible", keySaved: { $0 == "OPENAI_COMPATIBLE_API_KEY" }) == nil)
        #expect(ModelChoice.offer(provider: "Local", keySaved: noKeys) == nil)
    }

    @Test func savingAKeyLeavesTheDemoModel() {
        #expect(ModelChoice.providerAfterSavingKey(current: "Demo", account: "OPENAI_COMPATIBLE_API_KEY") == "OpenAI-compatible")
        #expect(ModelChoice.providerAfterSavingKey(current: "Local", account: "OPENAI_COMPATIBLE_API_KEY") == nil)
        #expect(ModelChoice.providerAfterSavingKey(current: "Demo", account: "NOT_A_KEY") == nil)
    }
}
