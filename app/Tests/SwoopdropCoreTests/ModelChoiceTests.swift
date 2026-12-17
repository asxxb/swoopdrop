import Testing
@testable import SwoopdropCore

/// Checks ModelChoice prompts for Demo mode and unkeyed remote endpoints.
@Suite struct ModelChoiceTests {
    let noKeys: (String) -> Bool = { _ in false }

    @Test func demoSaysPlainlyThatItNeverActs() {
        #expect(ModelChoice.demoNotice.contains("Demo mode"))
        #expect(ModelChoice.demoNotice.contains("never clicks or types"))
        #expect(ModelChoice.needsRealModel(demo: true, baseURL: "http://localhost:8000/v1", keySaved: { _ in true }))
    }

    @Test func demoWithRemoteUnkeyedEndpointPointsAtSettings() {
        let offer = ModelChoice.offer(demo: true, baseURL: "https://api.example.com/v1", keySaved: noKeys)
        #expect(offer != nil)
        #expect(offer?.canSwitchToConfigured == false)
        #expect(offer?.title == "Configure model")
        #expect(offer?.note.contains("never clicks or types") == true)
    }

    @Test func demoWithLocalOrKeyedEndpointCanSwitchDirectly() {
        let localOffer = ModelChoice.offer(demo: true, baseURL: "http://localhost:8000/v1", keySaved: noKeys)
        #expect(localOffer?.canSwitchToConfigured == true)
        #expect(localOffer?.title == "Use configured model")

        let keyedOffer = ModelChoice.offer(demo: true, baseURL: "https://api.example.com/v1", keySaved: { $0 == BrainLaunch.apiKeyAccount })
        #expect(keyedOffer?.canSwitchToConfigured == true)
    }

    @Test func remoteWithoutKeyPointsAtSettings() {
        let offer = ModelChoice.offer(demo: false, baseURL: "https://api.example.com/v1", keySaved: noKeys)
        #expect(offer != nil)
        #expect(offer?.canSwitchToConfigured == false)
        #expect(offer?.note.contains("Settings > Models") == true)
    }

    @Test func workingEndpointGetsNoOffer() {
        #expect(ModelChoice.offer(demo: false, baseURL: "https://api.example.com/v1", keySaved: { $0 == BrainLaunch.apiKeyAccount }) == nil)
        #expect(ModelChoice.offer(demo: false, baseURL: "http://localhost:8000/v1", keySaved: noKeys) == nil)
        #expect(!ModelChoice.needsRealModel(demo: false, agy: true, baseURL: "https://api.example.com/v1", keySaved: noKeys))
        #expect(ModelChoice.offer(demo: false, agy: true, baseURL: "https://api.example.com/v1", keySaved: noKeys) == nil)
        #expect(!ModelChoice.needsRealModel(demo: false, opencode: true, baseURL: "https://api.example.com/v1", keySaved: noKeys))
        #expect(ModelChoice.offer(demo: false, opencode: true, baseURL: "https://api.example.com/v1", keySaved: noKeys) == nil)
    }
}
