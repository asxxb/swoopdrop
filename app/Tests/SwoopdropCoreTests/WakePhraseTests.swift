import Testing
@testable import SwoopdropCore
@Test func wakePhraseIsRecognised() {
    #expect(WakePhrase.matches("Hey Swoopdrop"))
    #expect(WakePhrase.matches("hey swoop drop"))
    #expect(WakePhrase.matches("Hey, Swoop-drop!"))
    #expect(WakePhrase.matches("okay so hey swoopdrop open notes"))
}
@Test func otherSpeechDoesNotWake() {
    #expect(!WakePhrase.matches(""))
    #expect(!WakePhrase.matches("swoopdrop"))
    #expect(!WakePhrase.matches("hey there"))
    #expect(!WakePhrase.matches("they swoopdrop"))
    #expect(!WakePhrase.matches("open the second result"))
}
