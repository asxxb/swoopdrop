import Testing
@testable import SwoopdropCore
@Test func wakePhraseIsRecognised() {
    #expect(WakePhrase.matches("Swoopdrop"))
    #expect(WakePhrase.matches("hey swoop drop"))
    #expect(WakePhrase.matches("Hey, Swoop-drop!"))
    #expect(WakePhrase.matches("okay so hey swoopdrop open notes"))
    #expect(WakePhrase.matches("soopdrop"))
    #expect(WakePhrase.matches("woupdrop"))
    #expect(WakePhrase.matches("soup drop"))
    #expect(WakePhrase.matches("they swoopdrop"))
    #expect(WakePhrase.matches("Soup"))
    #expect(WakePhrase.matches("Hey soup"))
    #expect(WakePhrase.matches("hey, soup!"))
    #expect(WakePhrase.matches("okay so hey soup"))
    #expect(WakePhrase.matches("Soup soup group"))
}
@Test func otherSpeechDoesNotWake() {
    #expect(!WakePhrase.matches(""))
    #expect(!WakePhrase.matches("hey there"))
    #expect(!WakePhrase.matches("tomato soup"))
    #expect(!WakePhrase.matches("they soup"))
    #expect(!WakePhrase.matches("soup’s ready"))
    #expect(!WakePhrase.matches("hey soup’s ready"))
    #expect(!WakePhrase.matches("soupy"))
    #expect(!WakePhrase.matches("hey soupy"))
    #expect(!WakePhrase.matches("swoop"))
    #expect(!WakePhrase.matches("dropbox"))
    #expect(!WakePhrase.matches("open the second result"))
}
