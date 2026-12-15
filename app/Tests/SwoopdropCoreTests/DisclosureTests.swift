import Foundation
import Testing
@testable import SwoopdropCore

@Suite struct DisclosureTests {
    @Test func firstRunTextNamesTheProvider() {
        #expect(Disclosure.firstRun(recipients: ["OpenAI-compatible server"])
            == "Swoopdrop sends your screen, your voice and the text of the app you are using to OpenAI-compatible server, while it is running.")
        #expect(Disclosure.firstRun(recipients: ["Server A", "Server B"])
            == "Swoopdrop sends your screen, your voice and the text of the app you are using to Server A and Server B, while it is running.")
        #expect(Disclosure.firstRun(recipients: []).contains("on this Mac only"))
    }

    @Test func voiceThatStaysOnTheMacIsNotListedAsSent() {
        #expect(Disclosure.firstRun(recipients: ["OpenAI-compatible server"], voiceLocal: true)
            == "Swoopdrop sends your screen and the text of the app you are using to OpenAI-compatible server, while it is running. Your voice stays on this Mac.")
        #expect(Disclosure.recipients(provider: "OpenAI-compatible", apiKey: true, voiceLocal: true)
            == ["OpenAI-compatible server"])
        #expect(Disclosure.indicator(capture: .screen, targetApp: nil, recipients: ["OpenAI-compatible server"], voiceLocal: true)
            == "Sending your screen and app text to OpenAI-compatible server; your voice stays on this Mac")
        #expect(Disclosure.indicator(capture: .app, targetApp: "Safari", recipients: ["OpenAI-compatible server"], active: false, voiceLocal: true)
            == "Private: Safari only, shared with OpenAI-compatible server when you ask; your voice stays on this Mac")
        #expect(!Disclosure.indicator(capture: .screen, targetApp: nil, recipients: ["OpenAI-compatible server"], voiceLocal: true).contains("voice and"))
    }

    @Test func localVoiceWorksWithConsentAndNamedServers() {
        #expect(Disclosure.recipients(provider: "OpenAI-compatible", model: "gpt-4o", apiKey: false, voiceLocal: true)
            == ["OpenAI-compatible server"])
        #expect(Disclosure.recipients(provider: "Local", apiKey: false,
                                      localBaseURL: "http://gpu-box.lan:11434/v1", voiceLocal: true)
            == ["the Ollama server at gpu-box.lan"])
        #expect(Disclosure.recipients(provider: "Demo", apiKey: true, voiceLocal: true).isEmpty)
        #expect(Disclosure.recipients(provider: "Demo", apiKey: true, voiceLocal: false) == ["OpenAI-compatible server"])
    }

    @Test func localVoiceAndMemoryBothShow() {
        let both = Disclosure.firstRun(recipients: ["OpenAI-compatible server"], voiceLocal: true, memoryOn: true)
        #expect(both == "Swoopdrop sends your screen and the text of the app you are using to OpenAI-compatible server, while it is running. Your voice stays on this Mac. "
            + Disclosure.memorySent)
        #expect(!both.contains("your voice and"))
    }

    @Test func firstRunMentionsMemoryOnlyWhenOn() {
        let off = Disclosure.firstRun(recipients: ["OpenAI-compatible server"], memoryOn: false)
        let on = Disclosure.firstRun(recipients: ["OpenAI-compatible server"], memoryOn: true)
        #expect(off == Disclosure.firstRun(recipients: ["OpenAI-compatible server"]))  // unchanged when off
        #expect(!off.contains("Memory"))
        #expect(on == off + " " + Disclosure.memorySent)
        #expect(on.contains("recent tasks and stated preferences") && on.contains("~/.swoopdrop"))
        // A model on this Mac: memory stays there too.
        let local = Disclosure.firstRun(recipients: [], memoryOn: true)
        #expect(local.hasSuffix(Disclosure.memoryLocal))
        #expect(local.contains("stay on this Mac"))
    }

    @Test func recipientsAreEveryServerThatGetsData() {
        #expect(Disclosure.recipients(provider: "OpenAI-compatible", apiKey: true) == ["OpenAI-compatible server"])
        // Local and Demo models keep frames on the Mac when no remote STT key is sent.
        #expect(Disclosure.recipients(provider: "Local", apiKey: false).isEmpty)
        #expect(Disclosure.recipients(provider: "Demo", apiKey: false).isEmpty)
        #expect(Disclosure.recipients(provider: "Demo", apiKey: true) == ["OpenAI-compatible server"])
        #expect(Disclosure.list(["A", "B"]) == "A and B")
    }

    @Test func demoToCompatibleAsks() {
        var consent = Disclosure.Consent()
        consent.accept(Disclosure.recipients(provider: "Demo", apiKey: false))
        let remote = Disclosure.recipients(provider: "OpenAI-compatible", model: "gpt-4o", apiKey: false)
        #expect(!consent.covers(remote) && consent.unaccepted(remote) == ["OpenAI-compatible server"])
        #expect(!consent.covers(Disclosure.recipients(provider: "Demo", apiKey: true)))
    }

    /// The Local model stays "on this Mac" only when Ollama listens on a
    /// loopback address; any other host is named.
    @Test func nonLoopbackOllamaIsNotThisMac() {
        #expect(Disclosure.recipients(provider: "Local", apiKey: false).isEmpty)
        for url in ["http://localhost:11434/v1", "http://127.0.0.1:11434/v1", "http://[::1]:11434/v1"] {
            #expect(Disclosure.recipients(provider: "Local", apiKey: false, localBaseURL: url).isEmpty)
        }
        let remote = Disclosure.recipients(provider: "Local", apiKey: false,
                                           localBaseURL: "https://gpu-box.example.net/v1")
        #expect(remote == ["the Ollama server at gpu-box.example.net"])
        #expect(Disclosure.firstRun(recipients: remote).contains("to the Ollama server at gpu-box.example.net,"))
        #expect(!Disclosure.firstRun(recipients: remote).contains("this Mac"))
        #expect(Disclosure.recipients(provider: "Local", apiKey: false,
                                      localBaseURL: "http://192.168.1.20:11434/v1") == ["the Ollama server at 192.168.1.20"])
        #expect(!Disclosure.isLoopback(host: "127.example.com") && Disclosure.isLoopback(host: "127.0.0.2"))
        // A remote Ollama is a new recipient: accepting "this Mac" does not cover it.
        var consent = Disclosure.Consent()
        consent.accept([])
        #expect(!consent.covers(remote))
        // Where the brain reads it: the variable first, then the config file.
        let toml = "provider = \"ollama:x\"\n[base_urls]\nollama = \"http://gpu-box.example.net:11434/v1\" # remote\n"
        #expect(Disclosure.ollamaBaseURL(env: [:], configText: toml) == "http://gpu-box.example.net:11434/v1")
        #expect(Disclosure.ollamaBaseURL(env: ["SWOOPDROP_OLLAMA_BASE_URL": "http://10.0.0.5/v1"], configText: toml)
            == "http://10.0.0.5/v1")
        #expect(Disclosure.ollamaBaseURL(env: [:], configText: "base_urls.ollama = 'http://h/v1'\n") == "http://h/v1")
        #expect(Disclosure.ollamaBaseURL(env: [:], configText: "[base_urls]\nopenai = \"x\"\n") == nil)
        #expect(Disclosure.ollamaBaseURL(env: [:], configText: nil) == nil)
    }

    @Test func consentLoadsTheSetOrMigratesTheOldFlag() {
        #expect(Disclosure.Consent.load(stored: ["Server A"], legacyAccepted: true, legacyRecipients: { ["X"] }).stored == ["Server A"])
        let migrated = Disclosure.Consent.load(stored: nil, legacyAccepted: true, legacyRecipients: { ["Server A"] })
        #expect(migrated.covers(["Server A"]))
        #expect(!migrated.covers(["Server A", "Server B"]))
        #expect(Disclosure.Consent.load(stored: nil, legacyAccepted: false, legacyRecipients: { ["Server A"] }).accepted == nil)
        #expect(Disclosure.Consent.load(stored: [], legacyAccepted: false, legacyRecipients: { [] }).covers([]))
    }

    @Test func idleIndicatorSaysSharedWhenYouAsk() {
        #expect(Disclosure.menuBarTitle(capture: .screen, targetApp: nil, recipients: ["Server A"], active: false)
            == "Shared with Server A when you ask")
        #expect(Disclosure.menuBarTitle(capture: .app, targetApp: "Safari", recipients: ["Server A", "Server B"], active: false)
            == "Shared with Server A and Server B when you ask")
        #expect(Disclosure.indicator(capture: .screen, targetApp: nil, recipients: ["Server A"], active: false)
            .hasPrefix("Shared with Server A when you ask"))
        #expect(!Disclosure.indicator(capture: .screen, targetApp: nil, recipients: ["Server A"], active: false).contains("Sending"))
        #expect(Disclosure.menuBarTitle(capture: .app, targetApp: nil, recipients: ["Server A"]) == "Private: no app picked")
        #expect(Disclosure.menuBarTitle(capture: .screen, targetApp: nil, recipients: []) == "Stays on this Mac")
    }

    @Test func indicatorSaysWhatAndToWhom() {
        #expect(Disclosure.indicator(capture: .screen, targetApp: nil, recipients: ["Server A"])
            == "Sending your screen, voice and app text to Server A")
        #expect(Disclosure.indicator(capture: .app, targetApp: "Safari", recipients: ["Server A", "Server B"])
            == "Private: sending only Safari to Server A and Server B")
        #expect(Disclosure.indicator(capture: .app, targetApp: nil, recipients: ["Server A"]).contains("pick an app"))
        #expect(Disclosure.indicator(capture: .screen, targetApp: nil, recipients: []) == "Your screen, voice and app text stay on this Mac")
        #expect(Disclosure.menuBarTitle(capture: .screen, targetApp: nil, recipients: ["Server A", "Server B"]) == "Screen → Server A, Server B")
        #expect(Disclosure.menuBarTitle(capture: .app, targetApp: "Safari", recipients: ["Server A"]) == "Safari → Server A")
    }

    @Test func sessionCreateCarriesCaptureAndConfirmations() throws {
        let d = DisplayInfo(id: 1, widthPt: 100, heightPt: 100, scale: 2, originX: 0, originY: 0)
        let screen = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            SessionCreate(displays: [d], mode: .background, inputBackend: "ax+pid"))) as? [String: Any]
        #expect(screen?["capture"] as? String == "screen")
        #expect(screen?["confirmations"] == nil)  // default on: not sent
        let priv = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            SessionCreate(displays: [d], mode: .background, inputBackend: "ax+pid", targetApp: "FixtureApp",
                          capture: .app, confirmations: false))) as? [String: Any]
        #expect(priv?["capture"] as? String == "app")
        #expect(priv?["confirmations"] as? Bool == false)
    }
}
