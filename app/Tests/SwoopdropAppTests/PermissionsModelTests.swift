import AppKit
import Foundation
import Testing
@testable import SwoopdropApp

@Suite struct PermissionsModelTests {
    @MainActor @Test func pollRunsOnlyWhileWindowIsVisibleAndKeyAndStopsOnClose() {
        let model = PermissionsModel()
        var screenGranted = false
        var axGranted = false
        model.readScreen = { screenGranted }
        model.readAccessibility = { axGranted }

        // Without an attached window, poll does not start a timer.
        model.poll()
        #expect(!model.isPolling)

        // An off-screen / hidden window does not start polling either.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var active = false
        model.isWindowActive = { active }
        model.attach(to: window)
        #expect(!model.isPolling)

        // Visible + key starts polling; resignKey and willClose stop it.
        active = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(model.isPolling)

        active = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(!model.isPolling)

        screenGranted = true
        axGranted = true
        active = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(model.isPolling)
        #expect(model.screen && model.accessibility)

        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        #expect(!model.isPolling)

        model.detach()
        #expect(!model.isPolling)
    }
}
