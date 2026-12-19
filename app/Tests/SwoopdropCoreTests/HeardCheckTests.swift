import Testing
@testable import SwoopdropCore

@Test func addressesAreFlaggedForConfirmation() {
    #expect(HeardCheck.looksLikeAddress("send an email to urgent gmail.com"))
    #expect(HeardCheck.looksLikeAddress("email john at example dot com"))
    #expect(HeardCheck.looksLikeAddress("write to a@b.co"))
}

@Test func ordinaryRequestsAreNotFlagged() {
    #expect(!HeardCheck.looksLikeAddress("open the second result"))
    #expect(!HeardCheck.looksLikeAddress("search for invoices"))
    #expect(!HeardCheck.looksLikeAddress(""))
    #expect(!HeardCheck.looksLikeAddress("open Gmail and start a new message"))
    #expect(!HeardCheck.looksLikeAddress("check my Outlook calendar"))
}
