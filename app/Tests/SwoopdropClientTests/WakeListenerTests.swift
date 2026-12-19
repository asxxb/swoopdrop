import Foundation
import Testing
@testable import SwoopdropClient

final class WakeStub: SpeechTranscribing {
    var deviceID: UInt32?
    var onPartial: ((String) -> Void)?
    var onLevel: ((Double) -> Void)?
    var onError: ((String) -> Void)?
    var running = false
    var errorToThrow: Error?
    var startCount = 0
    var stopCount = 0
    func start(language: String) throws {
        startCount += 1
        if let errorToThrow { throw errorToThrow }
        running = true
    }
    func stop() async -> String {
        stopCount += 1
        running = false
        return ""
    }
}
struct WakeStubError: Error {}

private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<200 {
        if condition() { return }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
}

@Test func startListensWithoutALevelCallback() {
    let stub = WakeStub()
    stub.onLevel = { _ in }
    let w = WakeListener(recognizer: stub, recycleAfter: 3600, retryDelay: 0)
    w.start()
    #expect(w.state == .waiting)
    #expect(stub.running)
    #expect(stub.onLevel == nil)
}

@Test func wakePhraseReleasesTheMicAndFiresOnce() async {
    let stub = WakeStub()
    let w = WakeListener(recognizer: stub, recycleAfter: 3600, retryDelay: 0)
    var woke = 0
    w.onWake = { woke += 1 }
    w.start()
    stub.onPartial?("hey soup")
    stub.onPartial?("hey soup")
    await waitUntil { woke > 0 }
    #expect(woke == 1)
    #expect(w.state == .paused)
    #expect(!stub.running)
}

@Test func otherSpeechIsIgnored() {
    let stub = WakeStub()
    let w = WakeListener(recognizer: stub, recycleAfter: 3600, retryDelay: 0)
    var woke = 0
    w.onWake = { woke += 1 }
    w.start()
    stub.onPartial?("open the second result")
    #expect(woke == 0)
    #expect(w.state == .waiting)
    #expect(stub.running)
}

@Test func pauseReleasesTheMicAndResumeListensAgain() async {
    let stub = WakeStub()
    let w = WakeListener(recognizer: stub, recycleAfter: 3600, retryDelay: 0)
    w.start()
    await w.pause()
    #expect(w.state == .paused)
    #expect(!stub.running)
    w.resume()
    #expect(w.state == .waiting)
    #expect(stub.running)
    #expect(stub.startCount == 2)
}

@Test func aRecognizerErrorRestartsTheSession() async {
    let stub = WakeStub()
    let w = WakeListener(recognizer: stub, recycleAfter: 3600, retryDelay: 0)
    w.start()
    stub.onError?("boom")
    await waitUntil { stub.startCount == 2 }
    #expect(stub.startCount == 2)
    #expect(stub.running)
    #expect(w.state == .waiting)
}

@Test func aFailedStartTurnsItOffAndReportsWhy() {
    let stub = WakeStub()
    stub.errorToThrow = WakeStubError()
    let w = WakeListener(recognizer: stub, recycleAfter: 3600, retryDelay: 0)
    var message: String?
    w.onUnavailable = { message = $0 }
    w.start()
    #expect(w.state == .off)
    #expect(message != nil)
    #expect(stub.startCount == 1)
}

@Test func stopTurnsItOffAndDropsTheCallbacks() async {
    let stub = WakeStub()
    let w = WakeListener(recognizer: stub, recycleAfter: 3600, retryDelay: 0)
    w.start()
    await w.stop()
    #expect(w.state == .off)
    #expect(!stub.running)
    #expect(stub.onPartial == nil)
}
