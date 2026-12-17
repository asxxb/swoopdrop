import Foundation
import Speech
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

    var logs: [String] = []
    state.speechLogSink = { logs.append($0) }
    state.speechPermission = SpeechRecognitionPermission(readStatus: { .authorized }, request: { .authorized })

    let fake = StubSpeechTranscriber()
    fake.finalText = "click Wi-Fi"
    state.speechRecognizer = fake

    state.startListening()
    #expect(state.listening)
    #expect(fake.running)
    #expect(fake.startedLanguages == ["en"])
    #expect(logs.contains { $0.contains("push-to-talk") && $0.contains("authorized") })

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
    #expect(state.overlay.model.bubble == nil)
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

@MainActor
@Test func firstTalkKeyPressRequestsSpeechAuthorizationOnMainThreadWithAppActive() async {
    let state = onboardingState()
    state.status = .off
    var current = SFSpeechRecognizerAuthorizationStatus.notDetermined
    var activations = 0
    var requestCount = 0
    var requestedOnMainThread = false
    var logs: [String] = []
    state.speechLogSink = { logs.append($0) }
    state.speechPermission = SpeechRecognitionPermission(
        readStatus: { current },
        activateApp: { activations += 1 },
        request: {
            requestedOnMainThread = Thread.isMainThread
            requestCount += 1
            current = .authorized
            return .authorized
        }
    )
    let fake = StubSpeechTranscriber()
    state.speechRecognizer = fake

    // First talk-key press while .notDetermined requests permission instead of recording.
    state.startListening()
    for _ in 0..<40 where requestCount == 0 {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(requestCount == 1)
    #expect(activations == 1)
    #expect(requestedOnMainThread)
    #expect(!fake.running)
    #expect(!state.listening)
    #expect(logs.contains { $0.contains("push-to-talk") && $0.contains("notDetermined") })
    #expect(logs.contains { $0.contains("push-to-talk-after-request") && $0.contains("authorized") })
    // No open-Settings guidance shown once granted.
    #expect(SettingsView.speechButtonTitle(for: .authorized) == nil)
    #expect(SettingsView.speechSettingsGuidance(for: .authorized) == nil)

    // Next talk-key press runs normally without requesting again.
    state.startListening()
    #expect(state.listening)
    #expect(fake.running)
    #expect(requestCount == 1)
    #expect(logs.contains { $0.contains("push-to-talk") && $0.contains("authorized") })

    // Denied and restricted are final: never re-prompt, show open-Settings guidance only for those.
    for finalStatus in [SFSpeechRecognizerAuthorizationStatus.denied, .restricted] {
        var finalPrompts = 0
        let blocked = onboardingState()
        blocked.status = .off
        blocked.speechPermission = SpeechRecognitionPermission(
            readStatus: { finalStatus },
            activateApp: { Issue.record("Final status must not re-activate for prompt") },
            request: {
                finalPrompts += 1
                return finalStatus
            }
        )
        let spy = StubSpeechTranscriber()
        blocked.speechRecognizer = spy
        blocked.startListening()
        try? await Task.sleep(nanoseconds: 20_000_000)
        #expect(finalPrompts == 0)
        #expect(!spy.running)
        #expect(blocked.overlay.model.state == .error)
        #expect(blocked.overlay.model.labelText.contains("Open Settings > Speech"))
        #expect(SettingsView.speechButtonTitle(for: finalStatus) == "Open Settings")
        #expect(SettingsView.speechSettingsGuidance(for: finalStatus)?.contains("Privacy & Security > Speech Recognition") == true)
    }

    // .notDetermined shows "Allow" and no open-Settings guidance.
    #expect(SettingsView.speechButtonTitle(for: .notDetermined) == "Allow")
    #expect(SettingsView.speechSettingsGuidance(for: .notDetermined) == nil)
}

@MainActor
@Test func staleTranscriptClearsAndPanelHidesAfterSpokenCommandErrorAndEsc() async {
    let state = onboardingState()
    state.quietSessions = true
    state.status = .off
    state.followCursor = false
    state.overlay.model.followPointer = false
    state.overlay.model.visible = false  // isolate transcript panel visibility
    state.overlay.show()
    defer {
        state.session?.close()
        state.overlay.hide()
    }
    state.speechPermission = SpeechRecognitionPermission(readStatus: { .authorized }, request: { .authorized })

    let fake = StubSpeechTranscriber()
    fake.finalText = "click the Wi-Fi"
    state.speechRecognizer = fake

    // 1. After a spoken command: transcript clears, timer stops, panel hides; later typed task leaves it empty.
    state.startListening()
    fake.onPartial?("click the Wi-Fi")
    #expect(state.overlay.model.bubble?.text == "click the Wi-Fi")
    #expect(state.overlay.shouldShowPanels)
    #expect(state.overlay.hasVisiblePanels)
    #expect(state.overlay.isTimerRunning)

    state.stopListening()
    for _ in 0..<40 where state.pendingText.isEmpty {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(state.overlay.model.bubble == nil)
    #expect(!state.overlay.shouldShowPanels)
    #expect(!state.overlay.hasVisiblePanels)

    // Simulated completion of the task returns companion to idle and stops timer.
    state.overlay.model.set(state: .working)
    state.ask("open Safari")
    state.overlay.model.set(state: .done)
    state.overlay.model.set(state: .idle, text: "")
    #expect(state.overlay.model.bubble == nil)
    #expect(state.overlay.model.state == .idle)
    #expect(!state.overlay.isTimerRunning)
    #expect(!state.overlay.hasVisiblePanels)

    // 2. After recognition error: transcript is cleared immediately, panel hides, settles to idle cleanly.
    let errFake = StubSpeechTranscriber()
    state.speechRecognizer = errFake
    state.startListening()
    errFake.onPartial?("click the Wi-Fi")
    #expect(state.overlay.hasVisiblePanels)
    errFake.onError?("recognition failed")
    for _ in 0..<40 where errFake.stopCalls == 0 {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    try? await Task.sleep(nanoseconds: 10_000_000)
    #expect(state.overlay.model.bubble == nil)
    #expect(!state.overlay.shouldShowPanels)
    #expect(!state.overlay.hasVisiblePanels)
    state.overlay.model.set(state: .idle, text: "")
    #expect(!state.overlay.isTimerRunning)

    // 3. After Esc: transcript is cleared, recognizer stopped, companion returns to idle, timer stops, panel hides.
    let escFake = StubSpeechTranscriber()
    state.speechRecognizer = escFake
    state.startListening()
    escFake.onPartial?("click the Wi-Fi")
    #expect(state.overlay.model.bubble?.text == "click the Wi-Fi")
    #expect(state.overlay.hasVisiblePanels)
    state.cancelListening()
    for _ in 0..<40 where escFake.stopCalls == 0 {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(state.overlay.model.bubble == nil)
    #expect(state.overlay.model.state == .idle)
    #expect(!state.overlay.isTimerRunning)
    #expect(!state.overlay.shouldShowPanels)
    #expect(!state.overlay.hasVisiblePanels)
}

@MainActor
@Test func logoutAgyClearsActiveStateRunsLogoutAndMovesToNeedsLogin() async {
    let state = onboardingState()
    var applied = 0
    state.applyBrainSettings = { applied += 1 }
    state.useAgy = true
    state.agyQuota = [AgyQuota(name: "Gemini", remainingPercent: 80, resetsAt: nil)]
    state.agyStatus = .ready

    var ranArgs: [String] = []
    state.logoutAgy(find: { "/tmp/fake-agy" }) { path, args, _, done in
        #expect(path == "/tmp/fake-agy")
        ranArgs = args
        done(0)
    }

    #expect(!state.useAgy)
    #expect(state.agyQuota.isEmpty)
    #expect(applied == 1)
    #expect(ranArgs == ["logout"])

    for _ in 0..<40 where state.agyStatus == .loggingOut {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(state.agyStatus == .needsLogin)
}

@MainActor
@Test func deleteAgyLogsOutRemovesBinaryAndResetsToNotInstalled() async {
    let state = onboardingState()
    var applied = 0
    state.applyBrainSettings = { applied += 1 }
    state.useAgy = true
    state.agyQuota = [AgyQuota(name: "Gemini", remainingPercent: 50, resetsAt: nil)]
    state.agyStatus = .ready

    var installed = true
    var loggedOut = false
    state.deleteAgy(
        find: { installed ? "/tmp/fake-agy" : nil },
        run: { _, args, _, done in
            loggedOut = (args == ["logout"])
            done(0)
        },
        remove: {
            installed = false
            return []
        }
    )

    #expect(!state.useAgy)
    #expect(state.agyQuota.isEmpty)
    #expect(applied == 1)

    for _ in 0..<40 where state.agyStatus == .deleting {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(loggedOut)
    #expect(!installed)
    #expect(state.agyStatus == .notInstalled)
}

@MainActor
@Test func deleteAgyReportsErrorWhenRemovalFails() async {
    let state = onboardingState()
    state.agyStatus = .needsLogin
    state.deleteAgy(
        find: { "/opt/homebrew/bin/agy" },
        run: { _, _, _, done in done(0) },
        remove: { [("/opt/homebrew/bin/agy", "Permission denied")] }
    )

    for _ in 0..<40 where state.agyStatus == .deleting {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(state.agyStatus == .failed("Could not remove /opt/homebrew/bin/agy: Permission denied"))
}

@MainActor
@Test func useConfiguredModelLeavesCliAndDemoModes() {
    let state = onboardingState()
    var applied = 0
    state.applyBrainSettings = { applied += 1 }
    state.useAgy = true
    state.agyQuota = [AgyQuota(name: "Gemini", remainingPercent: 60, resetsAt: nil)]

    state.useConfiguredModel()
    #expect(!state.useAgy)
    #expect(!state.useOpencode)
    #expect(!state.demoMode)
    #expect(state.agyQuota.isEmpty)
    #expect(applied == 1)

    state.useOpencodeModel()
    #expect(state.useOpencode)
    #expect(state.providerSpec == "opencode:default")
    #expect(applied == 2)

    state.useConfiguredModel()
    #expect(!state.useOpencode)
    #expect(!state.useAgy)
    #expect(!state.demoMode)
    #expect(state.providerSpec == "openai-compatible:default")
    #expect(applied == 3)
}
