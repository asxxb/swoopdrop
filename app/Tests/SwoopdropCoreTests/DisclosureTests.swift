import Foundation
import Testing
@testable import SwoopdropCore

@Suite struct DisclosureTests {
    @Test func firstRunTextNamesTheEndpoint() {
        #expect(Disclosure.firstRun(recipients: ["api.example.com"])
            == "Swoopdrop sends your screen and the text of the app you are using to api.example.com, while it is running. Your voice stays on this Mac.")
        #expect(Disclosure.firstRun(recipients: ["Server A", "Server B"])
            == "Swoopdrop sends your screen and the text of the app you are using to Server A and Server B, while it is running. Your voice stays on this Mac.")
        #expect(Disclosure.firstRun(recipients: []).contains("on this Mac only"))
    }

    @Test func voiceAlwaysStaysOnThisMac() {
        #expect(Disclosure.recipients(baseURL: "https://api.example.com/v1")
            == ["api.example.com"])
        #expect(Disclosure.indicator(capture: .screen, targetApp: nil, recipients: ["api.example.com"])
            == "Sending your screen and app text to api.example.com; your voice stays on this Mac")
        #expect(Disclosure.indicator(capture: .app, targetApp: "Safari", recipients: ["api.example.com"], active: false)
            == "Private: Safari only, shared with api.example.com when you ask; your voice stays on this Mac")
        #expect(!Disclosure.indicator(capture: .screen, targetApp: nil, recipients: ["api.example.com"]).contains("voice and"))
    }

    @Test func loopbackAndDemoRecipients() {
        for url in ["", "http://localhost:8000/v1", "http://127.0.0.1:11434/v1", "http://[::1]:11434/v1"] {
            #expect(Disclosure.recipients(baseURL: url).isEmpty)
        }
        let remote = Disclosure.recipients(baseURL: "https://gpu-box.example.net/v1")
        #expect(remote == ["gpu-box.example.net"])
        #expect(Disclosure.firstRun(recipients: remote).contains("to gpu-box.example.net,"))
        #expect(!Disclosure.isLoopback(host: "127.example.com") && Disclosure.isLoopback(host: "127.0.0.2"))

        // Demo mode sends nothing even when baseURL is remote.
        #expect(Disclosure.recipients(baseURL: "https://api.example.com/v1", demo: true).isEmpty)

        // AGY and OpenCode send to their respective providers rather than any configured baseURL, unless in Demo mode.
        #expect(Disclosure.recipients(baseURL: "https://aseeb.space/v1", demo: false, agy: true) == [Disclosure.agyRecipient])
        #expect(Disclosure.firstRun(baseURL: "https://aseeb.space/v1", demo: false, agy: true).contains(Disclosure.agyRecipient))
        #expect(!Disclosure.firstRun(baseURL: "https://aseeb.space/v1", demo: false, agy: true).contains("aseeb.space"))
        #expect(Disclosure.recipients(baseURL: "https://aseeb.space/v1", demo: true, agy: true).isEmpty)

        #expect(Disclosure.recipients(baseURL: "https://aseeb.space/v1", demo: false, opencode: true) == [Disclosure.opencodeRecipient])
        #expect(Disclosure.firstRun(baseURL: "https://aseeb.space/v1", demo: false, opencode: true).contains(Disclosure.opencodeRecipient))
        #expect(!Disclosure.firstRun(baseURL: "https://aseeb.space/v1", demo: false, opencode: true).contains("aseeb.space"))
        #expect(Disclosure.recipients(baseURL: "https://aseeb.space/v1", demo: true, opencode: true).isEmpty)
    }

    @Test func localVoiceAndMemoryBothShow() {
        let both = Disclosure.firstRun(recipients: ["api.example.com"], memoryOn: true)
        #expect(both == "Swoopdrop sends your screen and the text of the app you are using to api.example.com, while it is running. Your voice stays on this Mac. "
            + Disclosure.memorySent)
        #expect(!both.contains("your voice and"))
    }

    @Test func firstRunMentionsMemoryOnlyWhenOn() {
        let off = Disclosure.firstRun(recipients: ["api.example.com"], memoryOn: false)
        let on = Disclosure.firstRun(recipients: ["api.example.com"], memoryOn: true)
        #expect(off == Disclosure.firstRun(recipients: ["api.example.com"]))
        #expect(!off.contains("Memory"))
        #expect(on == off + " " + Disclosure.memorySent)
        #expect(on.contains("recent tasks and stated preferences") && on.contains("~/.swoopdrop"))
        let local = Disclosure.firstRun(recipients: [], memoryOn: true)
        #expect(local.hasSuffix(Disclosure.memoryLocal))
        #expect(local.contains("stay on this Mac"))
    }

    @Test func consentAndEndpointChange() {
        var consent = Disclosure.Consent()
        consent.accept([])
        let remote = Disclosure.recipients(baseURL: "https://api.example.com/v1")
        #expect(!consent.covers(remote) && consent.unaccepted(remote) == ["api.example.com"])
        consent.accept(remote)
        #expect(consent.covers(remote))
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
            == "Sending your screen and app text to Server A; your voice stays on this Mac")
        #expect(Disclosure.indicator(capture: .app, targetApp: "Safari", recipients: ["Server A", "Server B"])
            == "Private: sending only Safari to Server A and Server B; your voice stays on this Mac")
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
