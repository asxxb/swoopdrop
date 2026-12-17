import AppKit
import SwoopdropClient
import SwoopdropCore
import SwiftUI
import Testing
@testable import SwoopdropApp

// MARK: - Contrast (WCAG 2.1 AA)

@Test func onboardingTextMeetsAAContrastInLightAndDark() {
    #expect(abs(OB.contrast(0x000000, 0xFFFFFF) - 21) < 0.01)
    for p in OB.textPairs {
        let light = OB.contrast(p.text.light, p.on.light)
        let dark = OB.contrast(p.text.dark, p.on.dark)
        #expect(light >= 4.5, "\(p.name), light: \(light)")
        #expect(dark >= 4.5, "\(p.name), dark: \(dark)")
    }
}

@Test func heroTextAndControlsStandOut() {
    // The welcome's words sit on the sky; every stop of it passes AA.
    for stop in OB.skyLight { #expect(OB.contrast(OB.heroInkHex.light, stop) >= 4.5) }
    for stop in OB.skyDark { #expect(OB.contrast(OB.heroInkHex.dark, stop) >= 4.5) }
    // Buttons and selected borders against the page: 3:1 for non-text (WCAG 1.4.11).
    #expect(OB.contrast(OB.actionHex.light, OB.surfaceHex.light) >= 3)
    #expect(OB.contrast(OB.actionHex.dark, OB.surfaceHex.dark) >= 3)
    #expect(OB.contrast(OB.okHex.light, OB.cardHex.light) >= 3)
    #expect(OB.contrast(OB.okHex.dark, OB.cardHex.dark) >= 3)
}

// MARK: - VoiceOver labels on every screen
//
// SwiftUI builds its AppKit accessibility tree only for a connected
// accessibility client, so a test process sees an empty tree. Instead every
// onboarding control sets its label and hint through `obControl` (and every
// heading or status through `obLabel`), which records what it set while the
// real view body runs. Each screen is rendered once and the record checked.

@MainActor
func onboardingState() -> AppState {
    KeychainStore.service = "com.swoopdrop.onboarding-tests"  // never the real keys
    let suite = "com.swoopdrop.app.onboarding-tests"
    let store = UserDefaults(suiteName: suite)!  // never the real settings
    store.removePersistentDomain(forName: suite)
    let s = AppState(store: store)
    s.keyIsSaved = { _ in false }
    s.baseURL = "https://api.example.com/v1"
    s.model = BrainLaunch.fallbackModel
    s.demoMode = false
    s.captureMode = .screen
    s.voiceOn = true
    s.consent = Disclosure.Consent(accepted: Set(s.recipients))
    return s
}

/// Renders one screen and returns what it gave VoiceOver. Yields the main
/// actor first, so tests in other suites waiting on the main queue keep running.
@MainActor
func spoken(_ step: OnboardingStep, _ state: AppState, openProvider: String? = "agy") async -> [OBAccessibilityLog.Entry] {
    try? await Task.sleep(nanoseconds: 2_000_000)
    _ = NSApplication.shared
    OBAccessibilityLog.entries = []
    OBAccessibilityLog.recording = true
    defer { OBAccessibilityLog.recording = false }
    let r = ImageRenderer(content: OnboardingView(state: state, flow: .walked(to: step), openProvider: openProvider).environment(\.onboardingStatic, true))
    r.scale = 0.25  // only the view bodies matter here, not the pixels
    let image = r.cgImage
    #expect(image != nil, "\(step.name): did not render")
    return OBAccessibilityLog.entries
}

/// What each screen must give VoiceOver, controls and text.
let expectedLabels: [OnboardingStep: [String]] = [
    .welcome: ["Swoopdrop", "Get started"],
    .model: ["Step 1 of 6: Model", "Pick your model", "Antigravity CLI", "Help with AGY CLI",
             "OpenCode", "Your own endpoint", "Another CLI", "Demo model", "Back", "Skip", "Continue"],
    .share: ["Step 2 of 6: What is sent", "What is sent, and to whom", "Swoopdrop sends your screen",
             "Share: Whole screen", "Share: Private mode: one app", "Back", "I understand"],
    .permissions: ["Let Swoopdrop see, hear and act", "Accessibility: ", "Screen Recording: ", "Microphone: ", "Speech Recognition: ", "Back", "Continue"],
    .voice: ["Talk to it", "to talk, in any app", "On-device Speech Recognition",
             "Also speak replies", "Play a test reply", "Skip", "Continue"],
    .modes: ["How it works with you", "Background", "Guide", "Private mode", "Press Escape twice to stop everything",
             "asks first", "Skip", "Continue"],
    .firstTry: ["Try it safely", "Show me", "Practice: ", "on your screen", "to open Swoopdrop from any app", "Open Swoopdrop at login",
                "Remember my recent tasks", "Back", "Done"],
]

@MainActor
@Test func everyOnboardingScreenGivesVoiceOverLabelsAndHints() async {
    let state = onboardingState()
    for step in OnboardingStep.allCases {
        let entries = await spoken(step, state)
        let labels = entries.map(\.label)
        #expect(entries.contains { $0.control }, "\(step.name): no controls")
        for want in expectedLabels[step] ?? [] {
            #expect(labels.contains { $0.contains(want) }, "\(step.name): nothing labelled \"\(want)\"")
        }
        for e in entries {
            #expect(!e.label.isEmpty, "\(step.name): an element with no label")
            if e.control { #expect(!(e.hint ?? "").isEmpty, "\(step.name): \"\(e.label)\" has no hint") }
        }
    }
}

@MainActor
@Test func skipIsNeverOfferedOnTheDisclosureOrPermissions() async {
    let state = onboardingState()
    for step in OnboardingStep.allCases {
        let offersSkip = await spoken(step, state).contains { $0.control && $0.label == "Skip" }
        #expect(offersSkip == OnboardingFlow.walked(to: step).canSkip, "\(step.name)")
        if step == .share || step == .permissions { #expect(!offersSkip, "\(step.name) offers Skip") }
    }
}

@MainActor
@Test func theDisclosureShownIsTheDisclosureTextWordForWord() async {
    let state = onboardingState()
    let entries = await spoken(.share, state)
    #expect(entries.contains { $0.label == state.disclosureText })
}

@MainActor
@Test func shareStepShowsAgyOrOpencodeRecipientWhenSelected() async {
    let state = onboardingState()
    state.baseURL = "https://aseeb.space/v1"
    state.demoMode = false
    state.useAgy = true
    #expect(state.shownRecipients == [Disclosure.agyRecipient])
    #expect(state.disclosureText.contains(Disclosure.agyRecipient))
    #expect(!state.disclosureText.contains("aseeb.space"))
    let agyEntries = await spoken(.share, state)
    #expect(agyEntries.contains { $0.label == state.disclosureText })

    state.useAgy = false
    state.useOpencode = true
    #expect(state.shownRecipients == [Disclosure.opencodeRecipient])
    #expect(state.disclosureText.contains(Disclosure.opencodeRecipient))
    #expect(!state.disclosureText.contains("aseeb.space"))
    let ocEntries = await spoken(.share, state)
    #expect(ocEntries.contains { $0.label == state.disclosureText })
}

@Test func infoPlistDeclaresSpeechRecognitionUsageDescription() throws {
    var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    for _ in 0..<6 {
        let candidate = dir.appendingPathComponent("app/Resources/Swoopdrop-Info.plist")
        if FileManager.default.fileExists(atPath: candidate.path) {
            let plist = try #require(NSDictionary(contentsOf: candidate) as? [String: Any])
            let desc = try #require(plist["NSSpeechRecognitionUsageDescription"] as? String)
            #expect(!desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            return
        }
        dir = dir.deletingLastPathComponent()
    }
    Issue.record("Swoopdrop-Info.plist not found")
}

@MainActor
@Test func permissionsFooterCountsAllFourPermissions() {
    let state = onboardingState()
    let all = OnboardingView(state: state, flow: .walked(to: .permissions), previewGrants: [true, true, true, true])
    #expect(all.footerNote == "4 of 4 allowed")
    let three = OnboardingView(state: state, flow: .walked(to: .permissions), previewGrants: [true, true, true, false])
    #expect(three.footerNote == "3 of 4 allowed")
}

@MainActor
@Test func modelProviderPanelsExposeVoiceOverLabelsAndHints() async {
    let state = onboardingState()
    let expected: [(provider: String, labels: [String])] = [
        ("endpoint", ["Base URL", "API key", "Save key", "Model name", "Refresh models"]),
        ("demo", ["Use the Demo model"]),
    ]
    for (provider, wantLabels) in expected {
        let entries = await spoken(.model, state, openProvider: provider)
        let labels = entries.map(\.label)
        for want in wantLabels {
            #expect(labels.contains { $0.contains(want) }, "\(provider): nothing labelled \"\(want)\"")
        }
        for e in entries {
            #expect(!e.label.isEmpty, "\(provider): an element with no label")
            if e.control { #expect(!(e.hint ?? "").isEmpty, "\(provider): \"\(e.label)\" has no hint") }
        }
    }

    // AGY ready and signed-out states expose Log out and Delete AGY CLI with labels and hints.
    for (status, wantControls) in [
        (AgyStatus.ready, ["Use AGY CLI", "Log out", "Delete AGY CLI"]),
        (AgyStatus.needsLogin, ["Sign in with Google", "Delete AGY CLI"]),
    ] {
        state.agyStatus = status
        let entries = await spoken(.model, state, openProvider: "agy")
        let labels = entries.map(\.label)
        for want in wantControls {
            #expect(labels.contains { $0.contains(want) }, "\(status): nothing labelled \"\(want)\"")
        }
        for e in entries {
            #expect(!e.label.isEmpty, "\(status): an element with no label")
            if e.control { #expect(!(e.hint ?? "").isEmpty, "\(status): \"\(e.label)\" has no hint") }
        }
    }
}
