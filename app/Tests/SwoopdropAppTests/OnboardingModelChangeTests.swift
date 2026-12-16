import Foundation
import SwoopdropClient
import SwoopdropCore
import Testing
@testable import SwoopdropApp

/// Checks endpoint settings changes, demo mode switching, and Keychain store isolation.

@Test func aChangeRestartsTheAppsBrainReconnectsAnOtherOneAndOnFirstRunDoesNothing() {
    #expect(BrainLaunch.settingsChange(brainRunning: true, sessionOpen: true) == .restart)
    #expect(BrainLaunch.settingsChange(brainRunning: true, sessionOpen: false) == .restart)
    #expect(BrainLaunch.settingsChange(brainRunning: false, sessionOpen: true) == .reconnect)
    #expect(BrainLaunch.settingsChange(brainRunning: false, sessionOpen: false) == .nothing)
}

@MainActor
@Test func togglingDemoAndConfiguredModelUpdatesState() {
    let state = onboardingState()
    var applied = 0
    state.applyBrainSettings = { applied += 1 }

    state.useDemoModel()
    state.applyBrainSettings()
    #expect(state.demoMode)
    #expect(state.providerSpec == "fake:demo")
    #expect(applied == 1)

    state.useConfiguredModel()
    #expect(!state.demoMode)
    #expect(state.providerSpec == "openai-compatible:default")
    #expect(applied == 2)
}

@MainActor
@Test func onFirstRunAModelChangeConnectsNothing() {
    let state = onboardingState()
    state.consent = Disclosure.Consent()  // first run: nothing accepted yet
    #expect(state.session == nil && !state.brain.running)

    state.useDemoModel()
    state.model = "qwen2.5vl:7b"

    #expect(state.session == nil)
    #expect(!state.needsDisclosure)
    #expect(state.status == .off)
    #expect(!state.brain.running)
}

@MainActor
@Test func spokenRepliesStayOffForUpgradingUsersAndKeepAnExplicitChoice() {
    let suite = "com.swoopdrop.app.voice-default-tests"
    guard let store = UserDefaults(suiteName: suite) else { return }
    store.removePersistentDomain(forName: suite)
    defer { store.removePersistentDomain(forName: suite) }
    store.set("https://api.example.com/v1", forKey: "baseURL")
    #expect(!AppState(store: store).voiceOn)
    store.set(true, forKey: "voiceOn")  // someone who turned it on keeps it
    #expect(AppState(store: store).voiceOn)
}

/// Tests run in parallel: each passes its own store, and the global
/// `AppState.store` is neither read nor written by that state.
@MainActor
@Test func anInjectedStoreIsTheOnlyOneTheStateReadsAndWrites() {
    let suite = "com.swoopdrop.app.injected-store-tests"
    guard let store = UserDefaults(suiteName: suite) else { return }
    store.removePersistentDomain(forName: suite)
    defer { store.removePersistentDomain(forName: suite) }
    let marker = "injected-\(UUID().uuidString)"
    store.set(marker, forKey: "brainURL")
    let state = AppState(store: store)
    #expect(state.brainURL == marker)
    state.model = marker
    #expect(store.string(forKey: "model") == marker)
    #expect(AppState.store.string(forKey: "model") != marker)
}

@MainActor
@Test func fetchModelsPopulatesAvailableModelsAndFallsBackWhenUnavailable() async {
    let state = onboardingState()
    state.baseURL = "https://api.example.com/v1"
    state.model = ""
    state.modelsFetch = { req in
        let url = try #require(req.url)
        #expect(url.absoluteString == "https://api.example.com/v1/models")
        let data = Data(#"{"data":[{"id":"gpt-4o"},{"id":"qwen2.5vl"}]}"#.utf8)
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (data, resp)
    }
    state.fetchModels()
    for _ in 0..<40 where state.fetchingModels { try? await Task.sleep(nanoseconds: 10_000_000) }
    #expect(state.availableModels == ["gpt-4o", "qwen2.5vl"])
    #expect(state.model == "gpt-4o")

    // On failure, availableModels clears and fallback model applies when model is empty.
    state.model = ""
    state.modelsFetch = { req in
        let resp = HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
        return (Data(), resp)
    }
    state.fetchModels()
    for _ in 0..<40 where state.fetchingModels { try? await Task.sleep(nanoseconds: 10_000_000) }
    #expect(state.availableModels.isEmpty)
    #expect(state.model == BrainLaunch.fallbackModel)
}

@Test func demoLineDoesNotPromiseNothingLeavesTheMac() {
    #expect(OnboardingView.demoLine.hasPrefix("Demo runs on this Mac and never acts."))
    #expect(!OnboardingView.demoLine.contains("Nothing leaves"))
}

final class StubSpeechTranscriber: SpeechTranscribing {
    var deviceID: UInt32?
    var onPartial: ((String) -> Void)?
    var onLevel: ((Double) -> Void)?
    var onError: ((String) -> Void)?
    var running = false
    var errorToThrow: Error?
    var finalText = ""
    var stopCalls = 0
    var startedLanguages: [String] = []

    func start(language: String) throws {
        startedLanguages.append(language)
        if let errorToThrow { throw errorToThrow }
        running = true
    }

    func stop() async -> String {
        stopCalls += 1
        running = false
        return finalText
    }
}

@MainActor
@Test func pushToTalkStreamsPartialsStopsAtIdleAndQueuesTranscriptWithPointer() async throws {
    let state = onboardingState()
    state.status = .off
    state.voiceLanguage = "en"
    state.readPointer = { CGPoint(x: 245.4, y: 180.6) }

    let fake = StubSpeechTranscriber()
    fake.finalText = "click Wi-Fi"
    state.speechRecognizer = fake

    state.startListening()
    #expect(state.listening)
    #expect(fake.running)
    #expect(fake.startedLanguages == ["en"])

    fake.onPartial?("click Wi")
    #expect(state.overlay.model.bubble?.text == "click Wi")
    #expect(state.overlay.model.bubble?.style == .transcript)

    state.stopListening()
    #expect(!state.listening)
    #expect(state.overlay.model.micLevel == 0)

    for _ in 0..<40 where state.pendingText.isEmpty {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(fake.stopCalls == 1)
    #expect(!fake.running)
    #expect(state.pendingText.count == 1)
    #expect(try #require(state.pendingText.first) == PendingText(
        text: "click Wi-Fi",
        replay: false,
        pointer: ClientState.Point(x: 245, y: 181),
        spoken: true
    ))

    // Unsupported language error shows clearly on companion and never opens listening state.
    let broken = StubSpeechTranscriber()
    broken.errorToThrow = OnDeviceSpeechError.onDeviceUnsupported("Arabic")
    state.speechRecognizer = broken
    state.startListening()
    #expect(!state.listening)
    #expect(state.overlay.model.state == .error)
    #expect(state.overlay.model.labelText.contains("On-device speech"))
}
