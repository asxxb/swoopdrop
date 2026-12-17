import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation
import Security
import Speech
import Testing
@testable import SwoopdropClient
@testable import SwoopdropCore

/// Everything here is offline: no screen capture, no microphone, no posted events.
@Suite struct ClientTests {
    // MARK: Self-test session switches

    @Test func sessionsCaptureAndTapByDefaultAndBlankFramesHoldNoPixels() throws {
        let cfg = SessionConfig()
        #expect(cfg.captureEnabled && cfg.inputTap && !cfg.blankFrames && cfg.flyToTargets)
        let jpeg = try #require(ClientSession.grayJPEG(width: 64, height: 40))
        #expect(jpeg.prefix(2) == Data([0xFF, 0xD8]))
        #expect(ClientSession.grayJPEG(width: 0, height: 40) == nil)
    }

    // MARK: Executor, dry-run

    @Test func wireModeCannotUpgradeInput() {
        var config = SessionConfig()
        config.mode = .drive
        let s = ClientSession(config: config)
        func backend(_ mode: String?) -> InputMode? {
            s.backend(for: WireCommand(cmdID: "c", line: "press a", frameSeq: nil, mode: mode))?.mode
        }
        #expect(backend("dry-run") == .dryRun)
        #expect(backend("drive") == nil)
        #expect(backend("background") == nil)
        #expect(backend(nil) == nil)
        s.userStop()
        #expect(backend("dry-run") == nil)
    }

    @Test func elementCommandsAreRefusedOutsideTheTargetApp() {
        let node = AXNode.application(pid: 1)  // launchd: never acted on, only its pid is read
        let snap = ElementSnapshot(role: "AXButton", name: "Send", frame: [0, 0, 10, 10], enabled: true, pid: 1)
        // No target app: no element command runs, in any mode (Guide refuses it before looking).
        for mode in InputMode.allCases {
            let out = Executor(mode: mode).executeElement(.pressElement(n: 1), node: node, expected: snap, mapping: nil)
            #expect(!out.ok && out.error == (mode == .guide ? Executor.guideRefusal : "no_target_app") && out.planned.isEmpty)
        }
        // The element belongs to another process than the target: refused before any AX read or action.
        let finder = Executor(mode: .background, targetApp: "com.apple.finder")
        if Apps.find("com.apple.finder") != nil {
            let out = finder.executeElement(.pressElement(n: 1), node: node, expected: snap, mapping: nil)
            #expect(!out.ok && out.error == "off_target_element" && finder.postedCount == 0)
        }
        // Element lines never run through the pixel path.
        let out = Executor(mode: .dryRun).execute(.pressElement(n: 1), mapping: nil)
        #expect(!out.ok && out.error?.hasPrefix("bad_command") == true)
    }

    @Test func driveTypeIntoElementNeverSendsKeysToAnotherApp() {
        // A field that takes AX focus but rejects AX text (web views, Electron),
        // while another app (pid 999) stays frontmost: no key event may be posted.
        let poster = RecordingPoster()
        let e = Executor(mode: .drive, targetApp: "FixtureApp", poster: poster)
        e.frontmostPID = { 999 }
        e.frontmostWait = 0.05
        var clicks = 0
        let out = e.typeIntoElement("Jev", pid: 42, mapping: nil, focus: { true }, axInsert: { nil },
                                    clickCenter: { clicks += 1; return ExecOutcome(ok: true, via: "stub-click") })
        #expect(!out.ok && out.error == "off_target_element")
        #expect(clicks == 1)  // it tried to bring the target forward first
        #expect(poster.log.isEmpty && e.postedCount == 0)
        // A refused click (e.g. another window covers the field) also posts no keys.
        let blocked = e.typeIntoElement("Jev", pid: 42, mapping: nil, focus: { false }, axInsert: { nil },
                                        clickCenter: { ExecOutcome(ok: false, error: "off_target_window: blocked", via: "none") })
        #expect(blocked.error == "off_target_window: blocked" && poster.log.isEmpty)
        // Once the target is frontmost the key fallback runs (recorded here, not posted).
        e.frontmostPID = { 42 }
        let typed = e.typeIntoElement("Jev", pid: 42, mapping: nil, focus: { true }, axInsert: { nil },
                                      clickCenter: { Issue.record("no click needed"); return ExecOutcome(ok: true, via: "x") })
        #expect(typed.ok && poster.log.contains { $0.0.kind == .unicode && $0.0.text == "Jev" })
    }

    @Test func backgroundTypeIntoElementKeepsItsKeyFallback() {
        // Background mode posts keys to the target's pid, so frontmost does not matter.
        let poster = RecordingPoster()
        let e = Executor(mode: .background, targetApp: "FixtureApp", poster: poster)
        e.frontmostPID = { 999 }
        let out = e.typeIntoElement("Jev", pid: 42, mapping: nil, focus: { true }, axInsert: { nil },
                                    clickCenter: { Issue.record("no click in background"); return ExecOutcome(ok: true, via: "x") })
        // Not refused for frontmost; whatever it posts goes to one process, never the system stream.
        #expect(out.error != "off_target_element")
        #expect(poster.log.allSatisfy { $0.1 != .system })
    }

    @Test func dryRunSessionChecksElementsAgainstItsTarget() {
        var config = SessionConfig()
        config.targetApp = "FixtureApp"
        let s = ClientSession(config: config)
        #expect(s.backend(for: WireCommand(cmdID: "c", line: "press #1", mode: "dry-run"))?.targetApp == "FixtureApp")
    }

    @Test func failedChordReleasesPostedModifier() {
        final class FailingPoster: EventPoster {
            var sent = [OSEvent]()
            func post(_ e: OSEvent, to target: PostTarget) throws {
                if e.key == "a" { throw PostError.noPostAccess }
                sent.append(e)
            }
        }
        let poster = FailingPoster()
        let ex = Executor(mode: .drive, poster: poster)
        #expect(!ex.execute(.press(keys: ["cmd", "a"]), mapping: nil).ok)
        #expect(poster.sent.map(\.kind) == [.keyDown, .keyUp])
        #expect(ex.held.isEmpty)
    }

    /// New defaults: Background (acting), the whole screen, confirmations on.
    @Test func sessionDefaultsAreBackgroundScreenAndConfirm() {
        let c = SessionConfig()
        #expect(c.mode == .background && c.captureMode == .screen && c.confirmations)
        #expect(!c.isPrivate && !c.interruptsOnInput)  // your own input does not stop Background
        var priv = SessionConfig()
        priv.targetApp = "FixtureApp"
        #expect(!priv.isPrivate)  // a target app alone is not Private mode
        priv.captureMode = .app
        #expect(priv.isPrivate)
        #expect(ClientSession(config: c).executor.restrictClicksToTarget == false)
        #expect(ClientSession(config: priv).executor.restrictClicksToTarget == true)
        var screenWithTarget = c
        screenWithTarget.targetApp = "FixtureApp"
        #expect(ClientSession(config: screenWithTarget).executor.restrictClicksToTarget == false)
        var drive = c
        drive.mode = .drive
        #expect(drive.interruptsOnInput)  // Drive and Dry-run still stop when you touch the mouse
        drive.mode = .dryRun
        #expect(drive.interruptsOnInput)
    }

    /// Screen mode: drive clicks are not limited to the target's windows
    /// (the agent may act on any window). Recording poster: nothing is posted.
    @Test func driveOnTheWholeScreenMayClickAnyWindow() {
        let poster = RecordingPoster()
        let ex = Executor(mode: .drive, targetApp: "FixtureApp", poster: poster)
        ex.restrictClicksToTarget = false
        ex.windowStack = { [StackedWindow(x: 120, y: 120, w: 60, h: 40, isTarget: false, owner: "Mail"),
                            StackedWindow(x: 100, y: 100, w: 200, h: 100, isTarget: true)] }
        let m = Mapping(shotW: 1000, shotH: 1000, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1000, heightPt: 1000, scale: 1))
        let other = ex.execute(.click(x: 150, y: 150, button: .left, count: 1), mapping: m)  // on Mail's window
        #expect(other.ok && other.via == "hid-events")
        let gap = ex.execute(.click(x: 700, y: 700, button: .left, count: 1), mapping: m)  // the desktop
        #expect(gap.ok)
        #expect(poster.log.allSatisfy { $0.1 == .system })
    }

    /// Drive mode posts HID events, which land on whatever is under the
    /// point: in Private mode, a press off the target's windows posts nothing
    /// and returns an error line the planner can act on.
    @Test func driveRefusesPressesOffTheTargetWindows() {
        let poster = RecordingPoster()
        let ex = Executor(mode: .drive, targetApp: "FixtureApp", poster: poster)
        ex.windowStack = { [StackedWindow(x: 100, y: 100, w: 200, h: 100, isTarget: true),
                            StackedWindow(x: 400, y: 100, w: 100, h: 100, isTarget: true)] }
        ex.pointerLocation = { (350, 150) }
        let m = Mapping(shotW: 1000, shotH: 1000, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1000, heightPt: 1000, scale: 1))

        let gap = ex.execute(.click(x: 350, y: 150, button: .left, count: 1), mapping: m)
        #expect(!gap.ok && gap.error?.hasPrefix("off_target_window: ") == true && gap.error!.contains("FixtureApp"))
        #expect(!ex.execute(.click(x: 96, y: 150, button: .left, count: 1), mapping: m).ok)  // padding
        #expect(!ex.execute(.holdMouse(button: .left), mapping: m).ok)  // at the pointer, in the gap
        #expect(poster.log.isEmpty && ex.held.isEmpty)

        let hit = ex.execute(.click(x: 150, y: 150, button: .left, count: 1), mapping: m)
        #expect(hit.ok && hit.via == "hid-events")
        #expect(poster.log.map(\.0.kind) == [.mouseMove, .mouseDown, .mouseUp])
        // Typing has no point and is not affected.
        #expect(ex.execute(.press(keys: ["a"]), mapping: m).ok)

        // Another app's window on top of the target's: the visible part
        // posts, the covered part posts nothing.
        ex.windowStack = { [StackedWindow(x: 120, y: 120, w: 60, h: 40, isTarget: false),
                            StackedWindow(x: 100, y: 100, w: 200, h: 100, isTarget: true)] }
        poster.clear()
        let covered = ex.execute(.click(x: 150, y: 150, button: .left, count: 1), mapping: m)
        #expect(!covered.ok && covered.error == "off_target_window: blocked by another app's window")
        #expect(poster.log.isEmpty)
        #expect(ex.execute(.click(x: 250, y: 150, button: .left, count: 1), mapping: m).ok)

        // Target app gone: nothing is pressed.
        ex.windowStack = { nil }
        #expect(ex.execute(.click(x: 150, y: 150, button: .left, count: 1), mapping: m).error == "no_target_app")
        // Without a target app (whole display) there is nothing to check.
        let free = Executor(mode: .drive, poster: RecordingPoster())
        free.windowStack = { [] }
        #expect(free.execute(.click(x: 350, y: 150, button: .left, count: 1), mapping: m).ok)
    }

    /// One CGWindowListCopyWindowInfo row.
    func row(_ pid: Int32, layer: Int, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
             alpha: Double = 1, number: Int = 0, name: String? = nil) -> [String: Any] {
        var r: [String: Any] = [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowLayer as String: NSNumber(value: layer),
         kCGWindowAlpha as String: NSNumber(value: alpha), kCGWindowNumber as String: NSNumber(value: number),
         kCGWindowBounds as String: ["X": x, "Y": y, "Width": w, "Height": h] as [String: CGFloat]]
        if let name { r[kCGWindowOwnerName as String] = name }
        return r
    }

    /// Every layer counts: a floating panel, banner, Dock or menu from
    /// another app over the target takes the click, so the point is refused.
    @Test func clickStackCountsWindowsOnEveryLayer() {
        let target: Int32 = 500, other: Int32 = 600, own: Int32 = 700
        func refused(_ info: [[String: Any]], _ x: Double, _ y: Double,
                     clickThrough: Set<Int> = [], takingClicks: [CGRect] = []) -> Bool {
            let stack = Executor.clickStack(info, target: target, own: own, ownClickThrough: clickThrough, ownTakingClicks: takingClicks)
            return CaptureSource.offWindow([OSEvent(.mouseDown, x: x, y: y)], stack: stack, pointer: (0, 0)) != nil
        }
        let base = row(target, layer: 0, 100, 100, 400, 300)

        // Floating panel (layer 3) from another pid over the target.
        let panel = [row(other, layer: 3, 150, 150, 100, 80), base]
        #expect(refused(panel, 200, 200))
        #expect(!refused(panel, 400, 300))
        // Notification banner (layer 23), Dock (layer 20), another app's menu (layer 101).
        #expect(refused([row(other, layer: 23, 300, 100, 200, 60), base], 350, 120))
        #expect(refused([row(other, layer: 20, 0, 350, 800, 80), base], 200, 380))
        #expect(refused([row(other, layer: 101, 120, 120, 150, 200), base], 130, 130))
        // A transparent (alpha 0) window from another app does not block.
        #expect(!refused([row(other, layer: 3, 150, 150, 100, 80, alpha: 0), base], 200, 200))

        // The target's own menu or popover above its window passes, and so
        // does the part of it that hangs off the window.
        let menu = [row(target, layer: 101, 450, 150, 150, 200), base]
        #expect(!refused(menu, 470, 200))
        #expect(!refused(menu, 550, 300))
        // Below the target's menu, another app's window still refuses outside it.
        #expect(refused([row(target, layer: 101, 450, 150, 150, 200), row(other, layer: 0, 0, 0, 800, 600), base], 300, 300))

        // Swoopdrop's own windows: skipped only when they ignore mouse events.
        let overlay = [row(own, layer: 1000, 0, 0, 800, 600, number: 42), base]
        #expect(!refused(overlay, 200, 200, clickThrough: [42]))
        #expect(refused(overlay, 200, 200))
        #expect(refused(overlay, 200, 200, clickThrough: [41]))
        // The pill on a click-through overlay still blocks.
        #expect(refused(overlay, 200, 200, clickThrough: [42], takingClicks: [CGRect(x: 180, y: 180, width: 60, height: 40)]))
        #expect(!refused(overlay, 300, 300, clickThrough: [42], takingClicks: [CGRect(x: 180, y: 180, width: 60, height: 40)]))
        // A window number in the click-through set but owned by another app still blocks.
        #expect(refused([row(other, layer: 3, 150, 150, 100, 80, number: 42), base], 200, 200, clickThrough: [42]))
        // Nothing under the point (desktop): refused.
        #expect(refused([base], 50, 50))
    }

    /// End to end through the executor: a floating panel from another pid
    /// on layer 3 over the target posts nothing.
    @Test func driveRefusesClicksUnderAnotherAppsFloatingPanel() {
        let poster = RecordingPoster()
        let ex = Executor(mode: .drive, targetApp: "FixtureApp", poster: poster)
        let info = [row(600, layer: 3, 150, 150, 100, 80, name: "Slack"), row(0, layer: 24, 0, 0, 1000, 24, name: "Window Server"),
                    row(500, layer: 0, 100, 100, 400, 300, name: "FixtureApp")]
        ex.windowStack = { Executor.clickStack(info, target: 500, own: 700, ownClickThrough: [], ownTakingClicks: []) }
        let m = Mapping(shotW: 1000, shotH: 1000, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1000, heightPt: 1000, scale: 1))

        // The brain gets a fixed line; only the local note names the app on top.
        let covered = ex.execute(.click(x: 200, y: 200, button: .left, count: 1), mapping: m)
        #expect(!covered.ok && covered.error == "off_target_window: blocked by another app's window")
        #expect(covered.localNote == "Blocked by Slack")
        #expect(!"\(covered.observedJSON)".contains("Slack"))
        // The menu bar belongs to the Window Server, not the target.
        let menuBar = ex.execute(.click(x: 40, y: 10, button: .left, count: 1), mapping: m)
        #expect(menuBar.error == "off_target_window: blocked by another app's window")
        #expect(menuBar.localNote == "Blocked by Window Server")
        // A gap (no window under the point) has no blocker and no note.
        let gap = ex.execute(.click(x: 700, y: 500, button: .left, count: 1), mapping: m)
        #expect(gap.error?.hasPrefix("off_target_window: ") == true && !gap.error!.contains("blocked by"))
        #expect(gap.localNote == nil)
        #expect(poster.log.isEmpty && ex.held.isEmpty)
        #expect(ex.execute(.click(x: 400, y: 300, button: .left, count: 1), mapping: m).ok)
    }

    /// The blocker is the first window under the point, including
    /// Swoopdrop's own pill, and a window without an owner name still reads.
    @Test func offTargetNamesTheFirstWindowUnderThePoint() {
        let info = [row(600, layer: 3, 150, 150, 100, 80, name: "Slack"), row(601, layer: 0, 120, 120, 300, 200, name: "Mail"),
                    row(602, layer: 0, 400, 380, 50, 50), row(500, layer: 0, 100, 100, 400, 300, name: "FixtureApp")]
        func blocker(_ x: Double, _ y: Double, pill: [CGRect] = []) -> String? {
            let stack = Executor.clickStack(info, target: 500, own: 700, ownClickThrough: [], ownTakingClicks: pill)
            return CaptureSource.offTarget([OSEvent(.mouseDown, x: x, y: y)], stack: stack, pointer: (0, 0))?.blocker?.owner
        }
        #expect(blocker(200, 200) == "Slack")  // Slack's panel is above Mail
        #expect(blocker(300, 300) == "Mail")
        #expect(blocker(200, 200, pill: [CGRect(x: 190, y: 190, width: 20, height: 20)]) == "Swoopdrop")
        #expect(blocker(410, 390) == nil)  // a window with no owner name
        for owner in [nil, ""] as [String?] {
            let msg = Executor.offTarget(app: "FixtureApp", blocker: StackedWindow(x: 0, y: 0, w: 1, h: 1, isTarget: false, owner: owner))
            #expect(msg.error == "off_target_window: blocked by another app's window")
            #expect(msg.localNote == "Blocked by another window")
        }
    }

    /// The session logs the local note and never puts it in the result it
    /// sends: the result carries only `error` and `observed`.
    @MainActor @Test func localNoteIsLoggedNotSent() {
        let s = ClientSession(config: SessionConfig())
        var logged = [String]()
        s.events.log = { logged.append($0) }
        let cmd = WireCommand(cmdID: "c1", line: "click 1 1", frameSeq: nil, mode: "drive")
        var out = ExecOutcome(ok: false, error: "off_target_window: blocked by another app's window", via: "none")
        out.localNote = "Blocked by Slack"
        let wire = String(decoding: try! JSONEncoder().encode(s.commandResult(cmd, out)), as: UTF8.self)
        #expect(wire.contains("blocked by another app") && !wire.contains("Slack"))
        s.inFlight = cmd
        s.finish(cmd, out)
        #expect(logged.contains("cmd c1: Blocked by Slack"))
    }

    @Test func keychainInsertOnlyWhenMissing() {
        var inserts = 0
        func insert() -> OSStatus { inserts += 1; return errSecSuccess }
        #expect(!KeychainWrite.save(update: { errSecAuthFailed }, insert: insert))
        #expect(KeychainWrite.save(update: { errSecSuccess }, insert: insert))
        #expect(inserts == 0)
        #expect(KeychainWrite.save(update: { errSecItemNotFound }, insert: insert))
        #expect(inserts == 1)
    }

    @MainActor @Test func stopCancelsWaitAndQueue() async throws {
        let s = ClientSession(config: SessionConfig())
        var results = [String]()
        s.events.commandDone = { cmd, _ in results.append(cmd.cmd_id) }
        s.queue = [
            WireCommand(cmdID: "before", line: "wait 10", frameSeq: nil, mode: "dry-run"),
            WireCommand(cmdID: "after", line: "press a", frameSeq: nil, mode: "dry-run")
        ]
        s.pump()
        #expect(s.busy)
        s.userStop()
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(results.isEmpty)
        #expect(!s.busy && s.queue.isEmpty && s.inFlight == nil)
    }

    @Test func dryRunPlansButPostsNothing() {
        let rec = RecordingPoster()
        let ex = Executor(mode: .dryRun, poster: rec)
        let m = Mapping(shotW: 1280, shotH: 831, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1512, heightPt: 982, scale: 2))
        let out = ex.execute(.click(x: 640, y: 415, button: .left, count: 1), mapping: m)
        #expect(out.ok)
        #expect(out.via == "dry-run")
        #expect(out.planned.map(\.kind) == [.mouseMove, .mouseDown, .mouseUp])
        #expect(ex.postedCount == 0)
        #expect(out.cursor != nil)
        // the recorder saw the plan, nothing went to the OS
        #expect(rec.log.count == 3)
    }

    @Test func dryRunTracksAndReleasesHeldInput() {
        let ex = Executor(mode: .dryRun, poster: RecordingPoster())
        _ = ex.execute(.hold(key: "shift"), mapping: nil)
        _ = ex.execute(.holdMouse(button: .left), mapping: nil)
        #expect(ex.held.names == ["shift", "mouse_left"])
        let released = ex.releaseAll()
        #expect(released == ["shift", "mouse_left"])
        #expect(ex.held.isEmpty)
        #expect(ex.releaseAll().isEmpty)
    }

    @Test func pointerCommandWithoutFrameFails() {
        let ex = Executor(mode: .dryRun, poster: RecordingPoster())
        let out = ex.execute(.click(x: 1, y: 1, button: .left, count: 1), mapping: nil)
        #expect(!out.ok)
        #expect(out.error == "no_frame_mapping")
    }

    @Test func nonInputCommandsAreAcknowledgedAsNoop() {
        let ex = Executor(mode: .dryRun, poster: RecordingPoster())
        #expect(ex.execute(.say(text: "hi"), mapping: nil).via == "noop")
        #expect(ex.execute(.note(text: "x"), mapping: nil).ok)
    }

    // MARK: Input tap with synthetic events

    func event(_ type: CGEventType, key: UInt16? = nil, tag: Int64 = 0) -> CGEvent {
        let ev: CGEvent
        if let key {
            ev = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type == .keyDown)!
        } else {
            ev = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 10, y: 10), mouseButton: .left)!
        }
        ev.setIntegerValueField(.eventSourceUserData, value: tag)
        return ev
    }

    @Test func tapReducesSyntheticEvents() {
        let k = UserInputTap.observe(.keyDown, event(.keyDown, key: 53), time: 1)
        #expect(k?.kind == .keyDown)
        #expect(k?.keyCode == 53)
        let m = UserInputTap.observe(.leftMouseDown, event(.leftMouseDown), time: 2)
        #expect(m?.kind == .mouseDown)
        #expect(m?.isOurs == false)
        let ours = UserInputTap.observe(.leftMouseDown, event(.leftMouseDown, tag: Swoopdrop.eventTag), time: 3)
        #expect(ours?.isOurs == true)
        #expect(UserInputTap.observe(.tapDisabledByTimeout, event(.leftMouseDown), time: 4) == nil)
    }

    @Test func tapInterruptsWhileBusyAndEscTwiceKills() {
        let tap = UserInputTap(clock: SessionClock())
        var busy = true
        tap.agentBusy = { busy }
        var seen: [InputArbiter.Decision] = []
        tap.onDecision = { d, _ in seen.append(d) }
        // our own click: ignored
        tap.handle(UserInputTap.observe(.leftMouseDown, event(.leftMouseDown, tag: Swoopdrop.eventTag), time: 1)!)
        // user's click while busy: interrupt
        tap.handle(UserInputTap.observe(.leftMouseDown, event(.leftMouseDown), time: 1.1)!)
        busy = false
        // Esc twice within 1 s while idle: kill
        tap.handle(UserInputTap.observe(.keyDown, event(.keyDown, key: 53), time: 2.0)!)
        tap.handle(UserInputTap.observe(.keyDown, event(.keyDown, key: 53), time: 2.5)!)
        #expect(seen == [.interrupt, .killAll])
    }

    @Test @MainActor func firstMicrophoneClickRequestsAccessAndUpdatesStatus() async {
        for answer in [AVAuthorizationStatus.authorized, .denied] {
            var current = AVAuthorizationStatus.notDetermined
            var prompts = 0
            let mic = MicrophonePermission(readStatus: { current }, request: {
                prompts += 1
                current = answer
                return answer == .authorized
            })
            #expect(prompts == 0)
            await mic.resolve { Issue.record("Settings opened before the first request") }
            #expect(prompts == 1)
            #expect(mic.status == answer)
            #expect(!mic.requesting)
        }
    }

    @Test @MainActor func existingMicrophoneDecisionOpensSettingsAndRefreshes() async {
        for initial in [AVAuthorizationStatus.denied, .restricted, .authorized] {
            var current = initial
            var opened = false
            let mic = MicrophonePermission(readStatus: { current }, request: {
                Issue.record("macOS already has a microphone decision")
                return false
            })
            await mic.resolve { opened = true }
            #expect(opened)
            current = .authorized
            mic.refresh()
            #expect(mic.status == .authorized)
        }
    }

    @Test @MainActor func firstSpeechRecognitionClickRequestsAccessAndUpdatesStatus() async {
        for answer in [SFSpeechRecognizerAuthorizationStatus.authorized, .denied] {
            var current = SFSpeechRecognizerAuthorizationStatus.notDetermined
            var prompts = 0
            var activations = 0
            var onMainThread = false
            let speech = SpeechRecognitionPermission(
                readStatus: { current },
                activateApp: { activations += 1 },
                request: {
                    onMainThread = Thread.isMainThread
                    prompts += 1
                    current = answer
                    return answer
                }
            )
            #expect(prompts == 0)
            #expect(!speech.needsOpenSettings)
            await speech.resolve { Issue.record("Settings opened before the first speech request") }
            #expect(prompts == 1)
            #expect(activations == 1)
            #expect(onMainThread)
            #expect(speech.status == answer)
            #expect(speech.needsOpenSettings == (answer == .denied))
            #expect(!speech.requesting)
        }
    }

    @Test @MainActor func deniedAndRestrictedAreFinalAndOpenSettingsOnlyForThose() async {
        for finalRefusal in [SFSpeechRecognizerAuthorizationStatus.denied, .restricted] {
            var current = finalRefusal
            var opened = false
            let speech = SpeechRecognitionPermission(
                readStatus: { current },
                activateApp: { Issue.record("No activation needed when opening Settings for final refusal") },
                request: {
                    Issue.record("requestAuthorization must never be called for final status \(finalRefusal)")
                    return .denied
                }
            )
            #expect(speech.needsOpenSettings)
            await speech.resolve { opened = true }
            #expect(opened)
            current = .authorized
            speech.refresh()
            #expect(speech.status == .authorized)
            #expect(!speech.needsOpenSettings)
        }

        // Authorized is already allowed: neither requests nor opens Settings.
        let authorized = SpeechRecognitionPermission(
            readStatus: { .authorized },
            request: {
                Issue.record("Already authorized")
                return .authorized
            }
        )
        #expect(!authorized.needsOpenSettings)
        await authorized.resolve { Issue.record("No open-Settings guidance when authorized") }
    }

    // MARK: Audio with generated buffers

    func sine(_ freq: Double, rate: Double, seconds: Double, amp: Float) -> AVAudioPCMBuffer {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let n = AVAudioFrameCount(rate * seconds)
        let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n)!
        b.frameLength = n
        for ch in 0..<2 {
            let p = b.floatChannelData![ch]
            for i in 0..<Int(n) { p[i] = amp * Float(sin(2 * .pi * freq * Double(i) / rate)) }
        }
        return b
    }

    @Test func levelFollowsLoudness() {
        #expect(AudioLevel.level([Int16](repeating: 0, count: 100)) == 0)
        let loud = (0..<480).map { Int16(16000 * sin(Double($0) / 3)) }
        let quiet = loud.map { $0 / 100 }
        #expect(AudioLevel.level(loud) > 0.8)
        #expect(AudioLevel.level(quiet) < AudioLevel.level(loud))
    }

    // MARK: Frame gate

    @Test func frameGateFindsChangedRegion() {
        var gate = FrameGate()
        let w = 64, h = 40
        var pixels = [UInt8](repeating: 128, count: w * h * 4)
        func grid() -> [UInt8] { pixels.withUnsafeBytes { FrameGate.grid(bytes: $0.baseAddress!, width: w, height: h, bytesPerRow: w * 4) } }
        #expect(gate.feed(grid(), width: 1280, height: 800) == [0, 0, 1280, 800])  // first frame: all
        #expect(gate.feed(grid(), width: 1280, height: 800) == nil)  // unchanged
        // paint the bottom-right quarter white
        for y in 20..<40 { for x in 32..<64 { let o = (y * w + x) * 4; pixels[o] = 255; pixels[o + 1] = 255; pixels[o + 2] = 255 } }
        let r = gate.feed(grid(), width: 1280, height: 800)
        #expect(r != nil)
        #expect(r![0] >= 600 && r![1] >= 380)
    }

    @Test func frameGateSeesAFewTypedCharacters() {
        // An 872 x 576 crop; three dark 2 px strokes (about one typed word in
        // a field) must register, and only near where they were drawn.
        let w = 872, h = 576
        var gate = FrameGate()
        var pixels = [UInt8](repeating: 240, count: w * h * 4)
        func grid() -> [UInt8] { pixels.withUnsafeBytes { FrameGate.grid(bytes: $0.baseAddress!, width: w, height: h, bytesPerRow: w * 4) } }
        _ = gate.feed(grid(), width: w, height: h)
        #expect(gate.feed(grid(), width: w, height: h) == nil)
        for stroke in 0..<3 {
            for y in 130..<150 { for x in (60 + stroke * 8)..<(62 + stroke * 8) { let o = (y * w + x) * 4; pixels[o] = 20; pixels[o + 1] = 20; pixels[o + 2] = 20 } }
        }
        let r = gate.feed(grid(), width: w, height: h)
        #expect(r != nil)
        // Overlaps the strokes (some 2 px strokes fall between sample points) and stays small.
        if let r { #expect(r[0] <= 78 && r[0] + r[2] >= 60 && r[1] <= 150 && r[1] + r[3] >= 130 && r[2] < 60 && r[3] < 40) }
    }

    @Test func cropRegionMapsCommandsBackToTheScreen() {
        // A frame cropped to an app window at (1044, 662) pt, 436 x 288 pt, 2x.
        let region = DisplayGeometry(id: 1, x: 1044, y: 662, widthPt: 436, heightPt: 288, scale: 2)
        let m = Mapping(shotW: 872, shotH: 576, display: region)
        let g = m.toGlobal(361, 220)
        #expect(abs(g.x - 1224.75) < 0.2 && abs(g.y - 772.25) < 0.2)
        let s = m.toShot(1224.75, 772.25)
        #expect(s?.x == 361 && s?.y == 220)
        #expect(m.toShot(10, 10) == nil)  // outside the crop
    }

    // MARK: Overlay math

    @Test func flightArcsUpAndLandsOnTarget() {
        let s = CGPoint(x: 100, y: 500), t = CGPoint(x: 700, y: 500)
        let f = Flight.plan(from: s, to: t, at: 0)
        #expect(f.control.y < 500)  // over, never under
        #expect(f.duration >= 0.55 && f.duration <= 1.2)
        let end = f.pose(at: f.duration)
        #expect(abs(end.point.x - 700) < 0.01 && abs(end.point.y - 500) < 0.01)
        let mid = f.pose(at: f.duration / 2)
        #expect(mid.point.y < 500)
        #expect(abs(mid.scale - 1.12) < 0.01)
        #expect(abs(mid.tilt) <= Theme.Buddy.maxTilt)
        #expect(!f.trail(at: f.duration / 2).isEmpty)
        #expect(f.trail(at: f.duration + 0.1).isEmpty)
        // also arcs up when flying right-to-left
        #expect(Flight.plan(from: t, to: s, at: 0).control.y < 500)
    }

    @Test func labelsMapToBuddyStates() {
        #expect(BuddyState(label: "Listening") == .listening)
        #expect(BuddyState(label: "Waiting for you") == .waiting)
        #expect(BuddyState(label: "Paused") == .paused)
        #expect(BuddyState(label: "whatever") == .idle)
    }

    @Test func confirmationCountsDownPausesOnHoverAndTimesOutToNo() {
        let m = BuddyModel()
        var answer: Bool?
        m.onConfirm = { _, ok in answer = ok }
        m.requestConfirm(id: "c1", summary: "Press Search", countdown: 3)
        let start = m.confirm!.start
        #expect(abs(m.confirm!.remaining(at: start + 1) - 2) < 0.01)
        var c = m.confirm!
        c.hoverStart = start + 1
        #expect(abs(c.remaining(at: start + 2.5) - 2) < 0.01)  // paused while hovered
        m.advance(pointer: .zero, now: start + 3.5)
        #expect(answer == false)  // time-out means no
        #expect(m.confirm == nil)
    }

    @Test func confirmWaitUsesTheShorterOfBrainAndSettings() {
        #expect(ClientSession.confirmWait(requested: 60, limit: 3) == 3)
        #expect(ClientSession.confirmWait(requested: 60, limit: 10) == 10)
        #expect(ClientSession.confirmWait(requested: 5, limit: 10) == 5)
        #expect(ClientSession.confirmWait(requested: .nan, limit: 3) == 3)
        #expect(ClientSession.confirmWait(requested: 60, limit: 0) == 10)
        var cfg = SessionConfig()
        cfg.confirmCountdown = 3
        #expect(ClientSession(config: cfg).confirmCountdown == 3)
    }

    @Test func leavingTheWaitingStateAnswersNoOnce() {
        let m = BuddyModel()
        var answers: [(String, Bool)] = []
        m.onConfirm = { id, ok in answers.append((id, ok)) }
        m.requestConfirm(id: "c1", summary: "Press Send", countdown: 10)
        m.showError("Brain disconnected")
        #expect(m.confirm == nil)
        #expect(answers.count == 1 && answers[0].0 == "c1" && answers[0].1 == false)
        // A user answer is sent once, not followed by a second "no".
        m.requestConfirm(id: "c2", summary: "Press Send", countdown: 10)
        m.answerConfirm(true)
        #expect(answers.count == 2 && answers[1].0 == "c2" && answers[1].1 == true)
    }

    @Test func bubbleTypesOnThenFades() {
        let b = BuddyModel.Bubble(text: "Found Jev. One result.", style: .say, start: 10)
        #expect(b.visible(at: 0) == 0)
        #expect(b.visible(at: 9.98) == 0)
        #expect(b.visible(at: 10.1) < b.text.count)
        #expect(b.visible(at: 11.0) == b.text.count)
        #expect(b.opacity(at: 11.0) == 1)
        #expect(b.expired(at: 20))
    }

    @Test func buddyModelIsAnimatingTracksActiveStatesAndSettles() {
        let m = BuddyModel()
        let p = Displays.pointer
        var t = BuddyModel.now
        #expect(!m.isAnimating(at: t))

        m.fly(to: CGPoint(x: p.x + 200, y: p.y + 200))
        #expect(m.isAnimating(at: t))
        // Step forward monotonically until flight lands, ripple fades, and spring settles.
        for _ in 0..<80 {
            t += 0.05
            m.advance(pointer: p, now: t)
        }
        #expect(!m.isAnimating(at: t))

        m.requestConfirm(id: "c1", summary: "Run", countdown: 3)
        #expect(m.isAnimating(at: t))
        m.answerConfirm(false)
        t += 0.05
        m.advance(pointer: p, now: t)
        #expect(!m.isAnimating(at: t))
    }

    @MainActor @Test func overlayControllerStartsAndStopsTimerAroundAnimation() {
        let overlay = OverlayController()
        overlay.setActiveForTesting(true)
        defer { overlay.hide() }
        #expect(!overlay.isTimerRunning)

        overlay.model.clickRipple(at: .zero, time: BuddyModel.now - 1.0)
        #expect(overlay.isTimerRunning)

        overlay.step()
        #expect(!overlay.isTimerRunning)

        overlay.model.fly(to: CGPoint(x: 500, y: 500))
        #expect(overlay.isTimerRunning)
        overlay.model.followPointer = false
        var t = BuddyModel.now
        for _ in 0..<60 {
            t += 0.05
            overlay.model.advance(pointer: Displays.pointer, now: t)
        }
        overlay.step()
        #expect(!overlay.isTimerRunning)
    }

    @Test func buddyModelDoesNotPublishUnchangedIdleState() {
        let m = BuddyModel()
        let p = Displays.pointer
        var t = BuddyModel.now
        m.advance(pointer: p, now: t)

        var publishes = 0
        let cancellable = m.objectWillChange.sink { _ in publishes += 1 }
        defer { cancellable.cancel() }

        for _ in 0..<20 {
            t += 0.05
            m.advance(pointer: p, now: t)
        }
        #expect(publishes == 0)

        m.set(state: .idle, text: "")
        #expect(publishes == 0)

        m.requestConfirm(id: "c1", summary: "Run", countdown: 5)
        let afterRequest = publishes
        m.hoverConfirm(false)
        #expect(publishes == afterRequest)
    }

    @MainActor @Test func overlayHidesEmptyPanelsAndKeepsOwnWindowsConsistent() throws {
        let overlay = OverlayController()
        overlay.setActiveForTesting(true)
        defer { overlay.hide() }

        #expect(overlay.shouldShowPanels)
        #expect(!overlay.drawing.shouldShowPanels)

        overlay.model.pillRect = CGRect(x: 100, y: 100, width: 80, height: 30)
        overlay.step()
        #expect(!OwnWindows.snapshot().takingClicks.isEmpty)

        overlay.model.visible = false
        #expect(!overlay.model.hasVisibleContent)
        #expect(!overlay.shouldShowPanels)
        #expect(OwnWindows.snapshot().takingClicks.isEmpty)

        overlay.model.visible = true
        #expect(overlay.shouldShowPanels)
        overlay.model.pillRect = CGRect(x: 100, y: 100, width: 80, height: 30)
        overlay.step()
        #expect(!OwnWindows.snapshot().takingClicks.isEmpty)

        let spec = DrawSpec(shape: .circle, nums: [100, 100, 20])
        try overlay.drawing.store.add(DrawItem(id: "d1", spec: spec,
                                               place: DrawPlacement(rect: CGRect(x: 80, y: 80, width: 40, height: 40),
                                                                    anchor: CGPoint(x: 100, y: 100)),
                                               start: BuddyModel.now))
        #expect(overlay.drawing.shouldShowPanels)
        overlay.drawing.store.clear(byUser: false)
        #expect(!overlay.drawing.shouldShowPanels)
    }

    @MainActor @Test func emptyAndStaleTranscriptsAreIgnoredAndClearedInOneSecond() {
        let overlay = OverlayController()
        overlay.model.visible = false
        overlay.show()
        defer { overlay.hide() }

        // Empty / whitespace transcripts never count as visible content or animate.
        overlay.model.transcript("   ")
        #expect(overlay.model.bubble == nil)
        #expect(!overlay.model.hasVisibleContent)
        #expect(!overlay.shouldShowPanels)
        #expect(!overlay.hasVisiblePanels)
        #expect(!overlay.isTimerRunning)

        // Direct empty Bubble is also ignored by hasVisibleContent & isAnimating.
        let now = BuddyModel.now
        overlay.model.bubble = BuddyModel.Bubble(text: "", style: .transcript, start: now)
        #expect(!overlay.model.hasVisibleContent(at: now))
        #expect(!overlay.model.isAnimating(at: now))

        // Active transcript shows panel + runs timer, then expires after 1 s and orders panel out.
        overlay.model.transcript("click the Wi-Fi")
        #expect(overlay.model.hasVisibleContent(at: now))
        #expect(overlay.model.isAnimating(at: now))
        #expect(overlay.shouldShowPanels)
        #expect(overlay.hasVisiblePanels)
        #expect(overlay.isTimerRunning)

        let later = (overlay.model.bubble?.start ?? now) + 1.05
        #expect(!overlay.model.hasVisibleContent(at: later))
        #expect(!overlay.model.isAnimating(at: later))

        overlay.model.expireTranscript(within: 0)
        overlay.step()
        #expect(overlay.model.bubble == nil)
        #expect(!overlay.shouldShowPanels)
        #expect(!overlay.hasVisiblePanels)
        #expect(!overlay.isTimerRunning)
        #expect(overlay.model.state == .idle)
    }

    @Test func swoopCursorTipAlignsAcrossMainAndNegativeOriginDisplays() {
        let width: CGFloat = Theme.Buddy.size
        let height = Theme.Buddy.height
        let tipInView = SwoopCursorShape.tip(width: width)
        // Unit tip matches tipInView inside width x height and stays pinned across scale.
        #expect(abs(SwoopCursorShape.unitTip.x * width - tipInView.x) < 1e-6)
        #expect(abs(SwoopCursorShape.unitTip.y * height - tipInView.y) < 1e-6)

        // Primary display at origin (0, 0) and secondary display left/above with negative origin.
        let displays: [(origin: CGPoint, size: CGSize, target: CGPoint)] = [
            (CGPoint(x: 0, y: 0), CGSize(width: 1440, height: 900), CGPoint(x: 720, y: 450)),
            (CGPoint(x: -1920, y: -120), CGSize(width: 1920, height: 1080), CGPoint(x: -420, y: 310)),
            // Edge targets: tip stays unshifted even when body/glow clip past the screen edge.
            (CGPoint(x: -1920, y: -120), CGSize(width: 1920, height: 1080), CGPoint(x: -1, y: 959)),
            (CGPoint(x: -1920, y: -120), CGSize(width: 1920, height: 1080), CGPoint(x: -1919, y: -119)),
        ]

        let model = BuddyModel()
        for entry in displays {
            let root = OverlayRootView(model: model, origin: entry.origin, size: entry.size)
            let localTip = root.local(entry.target)
            #expect(root.isTipOnScreen(localTip))

            let center = SwoopCursorShape.center(forTip: localTip, width: width)
            let topLeft = CGPoint(x: center.x - width / 2, y: center.y - height / 2)
            let placedLocalTip = CGPoint(x: topLeft.x + tipInView.x, y: topLeft.y + tipInView.y)
            let placedGlobalTip = CGPoint(x: entry.origin.x + placedLocalTip.x, y: entry.origin.y + placedLocalTip.y)

            #expect(abs(placedLocalTip.x - localTip.x) < 1e-6)
            #expect(abs(placedLocalTip.y - localTip.y) < 1e-6)
            #expect(abs(placedGlobalTip.x - entry.target.x) < 1e-6)
            #expect(abs(placedGlobalTip.y - entry.target.y) < 1e-6)
        }
    }

    @MainActor @Test func swoopCursorStateMappingsAndClockLifecycle() {
        #expect(BuddyView.mode(for: .idle) == .idle)
        #expect(BuddyView.mode(for: .working, actionCue: .pointing) == .normal)
        #expect(BuddyView.mode(for: .working, actionCue: .typing) == .text)
        #expect(BuddyView.mode(for: .working, actionCue: .dragging) == .drag)
        #expect(BuddyView.mode(for: .working, actionCue: .waiting) == .busy)
        #expect(BuddyView.mode(for: .waiting, confirming: false) == .busy)
        #expect(BuddyView.mode(for: .waiting, confirming: true) == .normal)
        #expect(BuddyView.mode(for: .thinking) == .loading)
        #expect(BuddyView.mode(for: .working, actionCue: .click, clickPhase: 0.4) == .click)
        #expect(BuddyView.mode(for: .idle, clickPhase: 0.2) == .click)

        let overlay = OverlayController()
        overlay.setActiveForTesting(true)
        overlay.model.followPointer = false
        defer { overlay.hide() }

        overlay.model.set(state: .thinking)
        #expect(overlay.isTimerRunning)

        overlay.model.set(state: .waiting)
        #expect(overlay.model.actionCue == nil)
        #expect(overlay.isTimerRunning)

        overlay.model.requestConfirm(id: "c1", summary: "Press Search", countdown: 10)
        #expect(BuddyView.mode(for: overlay.model.state, confirming: overlay.model.confirm != nil) == .normal)
        overlay.model.answerConfirm(false)

        overlay.model.set(state: .idle)
        overlay.step()
        #expect(!overlay.isTimerRunning)

        let now = BuddyModel.now
        overlay.model.clickRipple(at: CGPoint(x: 200, y: 200), time: now)
        #expect(overlay.isTimerRunning)
        overlay.model.advance(pointer: .zero, now: now + 0.3)
        #expect(abs((overlay.model.clickPhase(at: overlay.model.effectTime) ?? -1) - 0.5) < 0.05)
        overlay.model.advance(pointer: .zero, now: now + 0.7)
        overlay.step()
        #expect(overlay.model.clickPhase(at: overlay.model.effectTime) == nil)
        #expect(!overlay.isTimerRunning)
    }

    @MainActor @Test func sessionClearsTranscriptOnTaskStartTaskEndErrorAndEscWhileKeepingKillSwitch() {
        let overlay = OverlayController()
        overlay.model.visible = false
        overlay.show()
        defer { overlay.hide() }
        var cfg = SessionConfig()
        cfg.captureEnabled = false
        cfg.inputTap = false
        var escapedCalls = 0
        let s = ClientSession(config: cfg, overlay: overlay)
        s.events.escaped = { escapedCalls += 1 }
        s.start()

        // 1. Sending spoken/typed text clears transcript.
        overlay.model.transcript("click the Wi-Fi")
        #expect(overlay.hasVisiblePanels)
        s.sendSpokenText("click the Wi-Fi", pointer: CGPoint(x: 10, y: 20))
        #expect(overlay.model.bubble == nil)
        #expect(!overlay.hasVisiblePanels)

        // 2. Task active & task done clear any transcript and return companion to idle.
        overlay.model.transcript("click the Wi-Fi")
        s.handle(Envelope(type: EventType.taskUpdated, ts: 0, data: ["task_id": .string("t1"), "state": .string("active"), "title": .string("click")]))
        #expect(overlay.model.bubble == nil)

        overlay.model.transcript("click the Wi-Fi")
        s.handle(Envelope(type: EventType.labelUpdated, ts: 0, data: ["label": .string("Working")]))
        #expect(overlay.model.bubble == nil)
        s.handle(Envelope(type: EventType.taskUpdated, ts: 0, data: ["task_id": .string("t1"), "state": .string("done"), "title": .string("click")]))
        s.handle(Envelope(type: EventType.labelUpdated, ts: 0, data: ["label": .string("Listening")]))
        #expect(overlay.model.bubble == nil)
        #expect(overlay.model.state == .idle)
        #expect(!overlay.isTimerRunning)
        #expect(!overlay.hasVisiblePanels)

        // 3. Brain error clears transcript.
        overlay.model.transcript("click the Wi-Fi")
        s.handle(Envelope(type: EventType.error, ts: 0, data: ["code": .string("speech"), "message": .string("failed")]))
        #expect(overlay.model.bubble == nil)
        #expect(overlay.model.state == .error)

        // 4. Single Esc clears transcript & ink; Esc-Esc still stops into .paused ("Stopped").
        overlay.model.set(state: .working)
        overlay.model.transcript("click the Wi-Fi")
        s.escapePressed()
        #expect(escapedCalls == 1)
        #expect(overlay.model.bubble == nil)
        #expect(!overlay.hasVisiblePanels)

        s.userInput(.killAll)
        #expect(s.stopped)
        #expect(overlay.model.state == .paused)
        #expect(overlay.model.labelText == "Stopped")
    }

    @MainActor @Test func cursorFollowingDrivesLowRateTimerAndStopsWhenSettled() {
        let overlay = OverlayController()
        var cursor = Displays.pointer
        overlay.pointerProvider = { cursor }
        overlay.setActiveForTesting(true)
        defer { overlay.hide() }

        #expect(!overlay.isTimerRunning)
        #expect(!overlay.isFollowTimerRunning)

        // Move cursor away: followTimer runs at followHz (30 Hz), never the 60 Hz animation loop.
        cursor = CGPoint(x: cursor.x + 240, y: cursor.y + 120)
        overlay.onPointerMoved()
        #expect(!overlay.isTimerRunning)
        #expect(overlay.isFollowTimerRunning)

        // Advance follow steps until the buddy settles at cursor + restOffset.
        var t = BuddyModel.now
        for _ in 0..<75 where !overlay.model.cursorSettled {
            t += 1.0 / OverlayController.followHz
            overlay.model.followStep(pointer: cursor, now: t)
        }
        overlay.followStep()
        #expect(overlay.model.cursorSettled)
        #expect(!overlay.isFollowTimerRunning)
        #expect(!overlay.isTimerRunning)

        // Turning off followPointer ignores pointer moves.
        overlay.model.followPointer = false
        cursor = CGPoint(x: cursor.x + 100, y: cursor.y + 50)
        overlay.onPointerMoved()
        #expect(!overlay.isFollowTimerRunning)
        #expect(!overlay.isTimerRunning)
    }

    @Test func keyboardLayoutResolvesNamedKeysToFixedCodes() {
        #expect(KeyboardLayout.shared.resolve("return") == 36)
        #expect(KeyboardLayout.shared.resolve("escape") == 53)
        // character keys resolve through the live layout to some code that types them
        if let a = KeyboardLayout.shared.resolve("a") { #expect(a < 128) }
    }

    @Test func keyboardLayoutResolvesShiftedAndOptionPunctuationOverKeypad() async {
        let shiftMod = UInt32((0x0200 >> 8) & 0xff)
        let optionMod = UInt32((0x0800 >> 8) & 0xff)
        let shiftFlag = Keys.modifierFlags["shift"]!
        let optionFlag = Keys.modifierFlags["option"]!
        let table = KeyboardLayout.buildTable { code, ucMod in
            switch (code, ucMod) {
            case (0, 0): return "a"
            case (10, 0): return "\\"
            case (29, 0): return "0"
            case (30, 0): return "+"
            case (26, shiftMod): return "/"
            case (29, shiftMod): return "="
            case (43, shiftMod): return ";"
            case (10, optionMod): return "`"
            case (30, optionMod): return "]"
            case (33, optionMod): return "["
            case (75, 0): return "/"
            case (81, 0): return "="
            default: return nil
            }
        }
        #expect(table["\\"] == KeyStroke(code: 10, flags: 0))
        #expect(table["+"] == KeyStroke(code: 30, flags: 0))
        #expect(table["="] == KeyStroke(code: 29, flags: shiftFlag))
        #expect(table["/"] == KeyStroke(code: 26, flags: shiftFlag))
        #expect(table[";"] == KeyStroke(code: 43, flags: shiftFlag))
        #expect(table["["] == KeyStroke(code: 33, flags: optionFlag))
        #expect(table["]"] == KeyStroke(code: 30, flags: optionFlag))
        #expect(table["`"] == KeyStroke(code: 10, flags: optionFlag))

        // The live table is built on the main thread (TIS asserts that).
        await MainActor.run { KeyboardLayout.shared.warmUp() }
        for ch in ["=", "+", "-", "[", "]", ";", "\\", "/", "`", "'", ",", "."] {
            let stroke = KeyboardLayout.shared.resolveStroke(ch)
            #expect(stroke != nil)
            if let stroke { #expect(stroke.code <= 50) }
        }
    }

    @Test func keyboardLayoutResolvesFromBackgroundQueueWithoutCrash() async {
        await MainActor.run { KeyboardLayout.shared.warmUp() }
        let code: UInt16? = await withCheckedContinuation { c in
            DispatchQueue(label: "test.swoopdrop.exec").async {
                c.resume(returning: KeyboardLayout.shared.resolve("a"))
            }
        }
        #expect(code != nil && code! < 128)
    }

    // MARK: Regression tests for axType duplicate insertion

    @Test func axTypeWaitsForAsyncChromiumSelectedTextInsteadOfDuplicating() {
        // Electron/Chromium `contenteditable` starts with `"\n"` and applies
        // `kAXSelectedTextAttribute` asynchronously across renderer IPC.
        // Without settling, `axType` saw stale `"\n"`, called `kAXValueAttribute`,
        // returned nil, and fell back to `pid-events`, inserting the text twice.
        let ex = Executor(mode: .background, poster: RecordingPoster())
        ex.axTypeSettleTimeout = 0.05
        var sleeps = 0
        ex.axTypeSleep = { _ in sleeps += 1 }

        var readsAfterSet = 0
        var setCalls: [(String, String)] = []
        let phrase = "Push-to-talk is working now."
        let field = Executor.AXTextField(
            readValue: {
                if setCalls.isEmpty { return "\n" }
                readsAfterSet += 1
                // Stale for the first 2 reads, then updated by renderer IPC.
                return readsAfterSet >= 3 ? "\(phrase)\n" : "\n"
            },
            isSettable: { $0 == kAXSelectedTextAttribute || $0 == kAXValueAttribute },
            set: { attr, value in
                setCalls.append((attr, value))
                return true
            }
        )

        let out = ex.axType(phrase, field: field, planned: [])
        #expect(out?.ok == true)
        #expect(out?.via == "ax-insert")
        #expect(setCalls.count == 1 && setCalls[0].0 == kAXSelectedTextAttribute)
        #expect(sleeps == 2)
    }

    @Test func axTypeAcceptsNormalizedContentEditableAXValue() {
        // When `AXSelectedText` is unsupported and `before` is the empty-block
        // sentinel `"\n"`, drop the sentinel instead of writing `"\n" + text`,
        // and accept normalized `text + "\n"` after settling instead of falling
        // through to `pid-events` and duplicating the text.
        let ex = Executor(mode: .background, poster: RecordingPoster())
        ex.axTypeSettleTimeout = 0.05
        ex.axTypeSleep = { _ in }

        var readsAfterSet = 0
        var setCalls: [(String, String)] = []
        let phrase = "Hello from dictation."
        let field = Executor.AXTextField(
            readValue: {
                if setCalls.isEmpty { return "\n" }
                readsAfterSet += 1
                return readsAfterSet >= 2 ? "\(phrase)\n" : "\n"
            },
            isSettable: { $0 == kAXValueAttribute },
            set: { attr, value in
                setCalls.append((attr, value))
                return true
            }
        )

        let out = ex.axType(phrase, field: field, planned: [])
        #expect(out?.ok == true)
        #expect(out?.via == "ax-value")
        #expect(setCalls.count == 1 && setCalls[0].0 == kAXValueAttribute)
        #expect(setCalls[0].1 == phrase)

        // Preserve real multi-line prefixes (non-empty draft ending in newline).
        var multiWritten: String?
        let multiField = Executor.AXTextField(
            readValue: { multiWritten ?? "line 1\n" },
            isSettable: { $0 == kAXValueAttribute },
            set: { _, value in multiWritten = value; return true }
        )
        let multiOut = ex.axType("line 2", field: multiField, planned: [])
        #expect(multiOut?.ok == true && multiOut?.via == "ax-value")
        #expect(multiWritten == "line 1\nline 2")
    }

    @Test func axTypeAcceptsNBSPNormalizationAndSecureFieldsWithoutFallback() {
        let ex = Executor(mode: .background, poster: RecordingPoster())
        ex.axTypeSettleTimeout = 0.03
        ex.axTypeSleep = { _ in }

        // Contenteditable normalizing spaces to NBSP (U+00A0).
        var wrote = false
        let nbspField = Executor.AXTextField(
            readValue: { wrote ? "hello\u{00A0}world\n" : "\n" },
            isSettable: { $0 == kAXSelectedTextAttribute },
            set: { _, _ in wrote = true; return true }
        )
        let nbspOut = ex.axType("hello world", field: nbspField, planned: [])
        #expect(nbspOut?.ok == true && nbspOut?.via == "ax-insert")

        // Secure field never returns plaintext in AXValue; must not fall back and double-type.
        var secureSets = 0
        let secureField = Executor.AXTextField(
            isSecure: true,
            readValue: { "" },
            isSettable: { $0 == kAXSelectedTextAttribute || $0 == kAXValueAttribute },
            set: { _, _ in secureSets += 1; return true }
        )
        let secureOut = ex.axType("secret", field: secureField, planned: [])
        #expect(secureOut?.ok == true && secureOut?.via == "ax-insert")
        #expect(secureOut?.observed["value"] == nil)
        #expect(secureSets == 1)

        // Genuine AX no-op still returns nil so pid-events fallback remains available.
        var noopSets = 0
        let noopField = Executor.AXTextField(
            readValue: { "" },
            isSettable: { $0 == kAXSelectedTextAttribute || $0 == kAXValueAttribute },
            set: { _, _ in noopSets += 1; return true }
        )
        #expect(ex.axType("hello", field: noopField, planned: []) == nil)
        #expect(noopSets == 2)
    }

    @Test func axTypeRequiresCountIncreaseWhenAppendingDuplicateTextViaAXValue() {
        let ex = Executor(mode: .background, poster: RecordingPoster())
        ex.axTypeSettleTimeout = 0.02
        ex.axTypeSleep = { _ in }

        // Field already contains "hello"; if AXValue stays "hello!" without adding a second "hello", do not falsely accept.
        var changed = false
        let field = Executor.AXTextField(
            readValue: { changed ? "hello!" : "hello" },
            isSettable: { $0 == kAXValueAttribute },
            set: { _, _ in changed = true; return true }
        )
        #expect(ex.axType("hello", field: field, planned: []) == nil)

        // When it truly appends a second "hello", accept it.
        var appended = false
        let okField = Executor.AXTextField(
            readValue: { appended ? "hellohello" : "hello" },
            isSettable: { $0 == kAXValueAttribute },
            set: { _, _ in appended = true; return true }
        )
        let out = ex.axType("hello", field: okField, planned: [])
        #expect(out?.ok == true && out?.via == "ax-value")
    }

    @MainActor @Test func restingListeningLabelMapsToIdleUnlessMicOpen() throws {
        let overlay = OverlayController()
        let session = ClientSession(config: SessionConfig(), overlay: overlay)

        func sendLabel(_ label: String, detail: String? = nil) throws {
            let env = Envelope(type: EventType.labelUpdated, ts: 1,
                               data: try JSONValue.from(LabelUpdated(label: label, detail: detail)))
            session.handle(env)
        }

        // Resting brain Listening with closed mic -> static idle companion.
        try sendLabel("Listening")
        #expect(overlay.model.state == .idle)
        #expect(overlay.model.labelText.isEmpty)
        #expect(!overlay.model.isAnimating)

        // Open microphone -> Listening stays active and animated.
        session.microphoneOpen = true
        try sendLabel("Listening")
        #expect(overlay.model.state == .listening)
        #expect(overlay.model.labelText == "Listening")
        #expect(overlay.model.isAnimating)

        // Closing microphone returns subsequent Listening to static idle; Working still shows detail.
        session.microphoneOpen = false
        try sendLabel("Working", detail: "Click button")
        #expect(overlay.model.state == .working)
        #expect(overlay.model.labelText == "Click button")
        try sendLabel("Listening")
        #expect(overlay.model.state == .idle)
        #expect(!overlay.model.isAnimating)
    }

    @MainActor @Test func captureStartsOnDemandAndStopsAfterGraceDroppingFrames() async throws {
        let session = ClientSession(config: SessionConfig())
        session.captureGracePeriod = 0.05
        var starts = 0
        var stops = 0
        session.startCaptureOverride = { starts += 1 }
        session.stopCaptureOverride = { stops += 1 }

        // Session opens idle -> no ScreenCapturer started.
        session.opened()
        defer { session.close() }
        #expect(starts == 0)
        #expect(!session.capturing)

        // Push-to-talk starts capture, keeps frames buffered, then stops after grace period.
        session.microphoneOpen = true
        #expect(starts == 1)
        #expect(session.capturing)
        let dg = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 100, heightPt: 100, scale: 2)
        let f = CapturedFrame(jpeg: Data([0xFF, 0xD8]), seq: 1, ts: 0.1, width: 200, height: 200, display: dg)
        session.frames[f.seq] = f.mapping
        session.latest = f.mapping
        session.history.record(seq: f.seq, ts: f.ts, changedRect: f.changedRect)
        #expect(!session.frames.isEmpty && session.latest != nil)

        session.microphoneOpen = false
        #expect(session.hasScheduledCaptureStop)
        #expect(session.capturing)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(stops == 1)
        #expect(!session.capturing)
        #expect(session.frames.isEmpty && session.latest == nil && session.history.entries.isEmpty)

        // Task start triggers capture; grace timer is cancelled if a second task starts before it fires.
        let thinkEnv = Envelope(type: EventType.labelUpdated, ts: 1,
                                data: try JSONValue.from(LabelUpdated(label: "Thinking", detail: nil)))
        let idleEnv = Envelope(type: EventType.labelUpdated, ts: 2,
                               data: try JSONValue.from(LabelUpdated(label: "Listening", detail: nil)))
        session.handle(thinkEnv)
        #expect(starts == 2)
        #expect(session.capturing)
        session.handle(idleEnv)
        #expect(session.hasScheduledCaptureStop)
        try await Task.sleep(nanoseconds: 15_000_000)
        session.handle(thinkEnv)
        #expect(!session.hasScheduledCaptureStop)
        #expect(stops == 1)

        session.handle(idleEnv)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(stops == 2)
        #expect(!session.capturing)
    }

    @MainActor @Test func instantCommandsRunWithoutCapturedFrames() async throws {
        var cfg = SessionConfig()
        cfg.mode = .dryRun
        cfg.flyToTargets = false
        let session = ClientSession(config: cfg)
        session.connection.sentTap = { _ in }
        var done: [(String, ExecOutcome)] = []
        session.events.commandDone = { done.append(($0.line, $1)) }

        #expect(session.frames.isEmpty && session.latest == nil && !session.capturing)
        session.queue = [
            WireCommand(cmdID: "i1", line: "scroll 50 50 0 120", frameSeq: nil, mode: "dry-run"),
            WireCommand(cmdID: "i2", line: "press control+tab", frameSeq: nil, mode: "dry-run"),
            WireCommand(cmdID: "i3", line: "click 50 50", frameSeq: nil, mode: "dry-run"),
            WireCommand(cmdID: "i4", line: #"type "hello""#, frameSeq: nil, mode: "dry-run"),
        ]
        session.pump()
        for _ in 0..<200 where done.count < 4 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(done.count == 4)
        #expect(done.allSatisfy { $0.1.ok })
    }

    @MainActor @Test func stateTimerRunsOnlyDuringTasksAndPointerNotReadAtIdle() throws {
        let session = ClientSession(config: SessionConfig())
        session.startCaptureOverride = {}
        session.stopCaptureOverride = {}
        var frontReads = 0
        var pointerReads = 0
        var currentApp = "Finder"
        session.readFrontmostApp = {
            frontReads += 1
            return (currentApp, 100)
        }
        session.readPointer = {
            pointerReads += 1
            return CGPoint(x: 120, y: 240)
        }

        // Session open at idle -> workspace observer registered, no timer, no pointer reads.
        session.opened()
        defer { session.close() }
        #expect(session.stateObserver != nil)
        #expect(session.stateTimer == nil)
        #expect(frontReads == 1)
        #expect(pointerReads == 0)

        // Switching frontmost app notifies publishState without reading the pointer while idle.
        currentApp = "Notes"
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        #expect(frontReads == 2)
        #expect(pointerReads == 0)
        #expect(session.stateTimer == nil)

        // Starting a task runs the >= 2 s state timer and reads the pointer.
        let thinkEnv = Envelope(type: EventType.labelUpdated, ts: 1,
                                data: try JSONValue.from(LabelUpdated(label: "Thinking", detail: nil)))
        session.handle(thinkEnv)
        #expect(session.stateTimer != nil)
        #expect((session.stateTimer?.timeInterval ?? 0) >= 2.0)
        #expect(pointerReads == 1)

        // Task ends -> stateTimer stops immediately and pointer is not read at idle again.
        let idleEnv = Envelope(type: EventType.labelUpdated, ts: 2,
                               data: try JSONValue.from(LabelUpdated(label: "Listening", detail: nil)))
        session.handle(idleEnv)
        #expect(session.stateTimer == nil)
        currentApp = "Safari"
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        #expect(frontReads == 4)
        #expect(pointerReads == 1)
    }

    @Test func resolveAXClickUsesLocalFallbackAndLogsAXError() {
        let ex = Executor(mode: .background, poster: RecordingPoster())
        let point = CGPoint(x: 120, y: 20)

        // When coarse hit has no AXPress, local fallback resolves an actionable element and succeeds.
        let hit = Executor.AXClickNode(role: "AXGroup", actions: [])
        let switchNode = Executor.AXClickNode(
            role: "AXSwitch",
            actions: [kAXPressAction],
            summary: ["role": "AXSwitch", "title": "Wi-Fi"],
            performPress: { .success }
        )
        let okRes = ex.resolveAXClick(hit: hit, localLookup: { _ in switchNode }, planned: [], cursor: point)
        #expect(okRes.outcome?.ok == true)
        #expect(okRes.outcome?.via == "ax-press")
        #expect(okRes.outcome?.observed["title"] == "Wi-Fi")

        // When AXUIElementPerformAction returns an AXError, resolveAXClick reports the AXError code for logging.
        let broken = Executor.AXClickNode(
            role: "AXTab",
            actions: [kAXPressAction],
            performPress: { .cannotComplete }
        )
        let errRes = ex.resolveAXClick(hit: broken, localLookup: { _ in nil }, planned: [], cursor: point)
        #expect(errRes.outcome == nil)
        #expect(errRes.axError?.contains("cannotComplete (-25204)") == true)
        #expect(errRes.logDetail?.contains("AXPress AXTab failed: cannotComplete (-25204)") == true)
    }

    @Test func backgroundCoordinateClickFailsLoudlyWhenTargetNotFrontmost() {
        let poster = RecordingPoster()
        let ex = Executor(mode: .background, poster: poster)
        ex.preferAX = false
        ex.pointPID = { _ in 42 }
        ex.frontmostPID = { 999 }
        let m = Mapping(shotW: 128, shotH: 96, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 128, heightPt: 96, scale: 1))

        let denied = ex.execute(.click(x: 50, y: 40, button: .left, count: 1), mapping: m)
        #expect(!denied.ok)
        #expect(denied.via == "none")
        #expect(denied.error == "this app ignores background clicks; use Drive")
        #expect(poster.log.isEmpty)

        // When target app is frontmost, coordinate fallback posts events normally.
        ex.frontmostPID = { 42 }
        let ok = ex.execute(.click(x: 50, y: 40, button: .left, count: 1), mapping: m)
        #expect(ok.ok && ok.via == "pid-events" && !poster.log.isEmpty)
    }

    @Test func backgroundCaptureHidesOSCursor() {
        #expect(!ClientSession.captureShowsCursor(for: .background))
        #expect(ClientSession.captureShowsCursor(for: .drive))
        #expect(ClientSession.captureShowsCursor(for: .dryRun))
        #expect(ClientSession.captureShowsCursor(for: .guide))
    }

    @MainActor @Test(.enabled(if: BrainProcessTests.hasVenv)) func openAICompatibleDoneReturnsCompanionToIdleAndStopsTimer() async throws {
        // Spin up a local mock OpenAI-compatible server + real swoopdrop.cli serve
        // returning Turn 1 acting command (move -> Working + flyToTargets), Turn 2 done.
        let srvScript = """
        import http.server, json
        state = {"n": 0}
        class H(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a): pass
            def do_POST(self):
                n = int(self.headers.get("content-length", 0))
                self.rfile.read(n)
                state["n"] += 1
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.end_headers()
                line = "move 200 200\\n" if state["n"] % 2 == 1 else 'done "clicked"\\n'
                payload = json.dumps({"choices": [{"delta": {"content": line}}]})
                self.wfile.write(f"data: {payload}\\n\\ndata: [DONE]\\n\\n".encode())
        s = http.server.HTTPServer(("127.0.0.1", 0), H)
        print(s.server_address[1], flush=True)
        s.serve_forever()
        """
        let http = Process()
        http.executableURL = URL(fileURLWithPath: BrainProcessTests.venvPython)
        http.arguments = ["-u", "-c", srvScript]
        let pipe = Pipe()
        http.standardOutput = pipe
        try http.run()
        defer { http.terminate(); http.waitUntilExit() }

        var portStr = ""
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let chunk = pipe.fileHandleForReading.availableData
            if !chunk.isEmpty {
                portStr += String(decoding: chunk, as: UTF8.self)
                if portStr.contains("\n") { break }
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let httpPort = try #require(Int(portStr.trimmingCharacters(in: .whitespacesAndNewlines)))

        let brainPort = BrainProcessTests().freePort()
        let b = BrainProcess()
        b.install = BrainLaunch.Install(python: BrainProcessTests.venvPython, root: BrainProcessTests.root)
        b.logURL = BrainProcessTests().scratchLog("repro-done")
        b.baseEnvironment = [
            "OPENAI_COMPATIBLE_API_KEY": "test-key",
            "SWOOPDROP_OPENAI_COMPATIBLE_BASE_URL": "http://127.0.0.1:\(httpPort)/v1",
        ]
        #expect(b.start(host: "127.0.0.1", port: brainPort, providerSpec: "openai-compatible:mock-model", keys: [:]) == .started)
        defer { b.stop() }

        for mode in [InputMode.background, .drive] {
            let overlay = OverlayController()
            overlay.model.visible = true
            overlay.model.followPointer = true
            overlay.show()
            defer { overlay.hide() }

            var cfg = SessionConfig()
            cfg.brainURL = URL(string: "ws://127.0.0.1:\(brainPort)/v1/session")!
            cfg.mode = mode
            cfg.driveConsent = (mode == .drive)
            cfg.captureEnabled = false
            cfg.blankFrames = true
            cfg.inputTap = false
            cfg.flyToTargets = true
            cfg.speech = nil

            let session = ClientSession(config: cfg, overlay: overlay)
            var connected = false
            var doneTask = false
            var seenLabels: [String] = []
            session.events.connected = { _ in connected = true }
            session.events.label = { seenLabels.append($0.label) }
            session.events.task = { t in if t.state == "done" { doneTask = true } }
            session.start()
            defer { session.close() }

            let t0 = Date().addingTimeInterval(5)
            while !connected && Date() < t0 { try await Task.sleep(nanoseconds: 20_000_000) }
            #expect(connected)

            session.sendText("click button")
            let t1 = Date().addingTimeInterval(10)
            while (!doneTask || !seenLabels.contains("Working") || seenLabels.last != "Listening") && Date() < t1 {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            // Allow any flight/ripple from move to finish; 60 Hz timer must then stop.
            let t2 = Date().addingTimeInterval(2.5)
            while (overlay.isTimerRunning || overlay.model.isAnimating) && Date() < t2 {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            #expect(doneTask)
            #expect(seenLabels == ["Listening", "Thinking", "Working", "Listening"])
            #expect(overlay.model.state == .idle, "mode=\(mode) state=\(overlay.model.state) labelText=\(overlay.model.labelText)")
            #expect(overlay.model.labelText.isEmpty)
            #expect(overlay.model.pillRect == nil)
            #expect(!overlay.model.isAnimating)
            #expect(!overlay.isTimerRunning)

            // A stale task.updated(done) (from publish_tasks history) must not leave .idle or restart the timer.
            let staleDone = Envelope(type: EventType.taskUpdated, ts: 99,
                                     data: try JSONValue.from(TaskUpdated(taskID: "old", state: "done", title: "old", notes: nil, origin: "user")))
            session.handle(staleDone)
            #expect(overlay.model.state == .idle)
            #expect(!overlay.isTimerRunning)
        }
    }

    // MARK: On-device Speech Recognition (Commit 1)

    @Test @MainActor func speechRecognitionPermissionRequestsOnceAndOpensSettingsAfterDecision() async {
        for answer in [SFSpeechRecognizerAuthorizationStatus.authorized, .denied] {
            var current = SFSpeechRecognizerAuthorizationStatus.notDetermined
            var prompts = 0
            let perm = SpeechRecognitionPermission(readStatus: { current }, request: {
                prompts += 1
                current = answer
                return answer
            })
            await perm.resolve { Issue.record("Settings opened before prompt") }
            #expect(prompts == 1)
            #expect(perm.status == answer)
            #expect(!perm.requesting)
        }
        var current = SFSpeechRecognizerAuthorizationStatus.denied
        var opened = false
        let perm = SpeechRecognitionPermission(readStatus: { current }, request: {
            Issue.record("Should not prompt after denied")
            return .denied
        })
        await perm.resolve { opened = true }
        #expect(opened)
        current = .authorized
        perm.refresh()
        #expect(perm.status == .authorized)
    }

    final class FakeSpeechSession: OnDeviceRecognitionSession {
        var isAvailable = true
        var supportsOnDeviceRecognition = true
        var usedRequiresOnDeviceRecognition = true
        var started = false
        var ended = false
        var released = false
        var appendedBuffers = 0
        var onPartial: (@Sendable (String) -> Void)?
        var onFinal: (@Sendable (String) -> Void)?
        var onFailure: (@Sendable (String) -> Void)?

        func start(
            onPartial: @escaping @Sendable (String) -> Void,
            onFinal: @escaping @Sendable (String) -> Void,
            onFailure: @escaping @Sendable (String) -> Void
        ) throws {
            started = true
            self.onPartial = onPartial
            self.onFinal = onFinal
            self.onFailure = onFailure
        }

        func append(_ buffer: AVAudioPCMBuffer) { appendedBuffers += 1 }
        func endAudio() { ended = true }
        func stopAndRelease() { released = true }
    }

    final class FakeSpeechAudioEngine: SpeechAudioEngine {
        var isRunning = false
        var starts = 0
        var stops = 0
        var onBuffer: ((AVAudioPCMBuffer) -> Void)?

        func start(deviceID: UInt32?, onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
            starts += 1
            isRunning = true
            self.onBuffer = onBuffer
        }

        func stop() {
            isRunning = false
            stops += 1
            onBuffer = nil
        }
    }

    @Test @MainActor func onDeviceSpeechStreamsPartialsEnforcesOnDeviceStopsCleanlyAndFallsBackAfterTimeout() async throws {
        // 1. Unsupported language / denied permission fail loudly without starting audio or server fallback.
        let unsupportedSession = FakeSpeechSession()
        unsupportedSession.supportsOnDeviceRecognition = false
        let unsupportedEngine = FakeSpeechAudioEngine()
        let unsupported = OnDeviceSpeechRecognizer(
            readAuthStatus: { .authorized },
            makeSession: { _ in unsupportedSession },
            makeEngine: { unsupportedEngine }
        )
        #expect(throws: OnDeviceSpeechError.onDeviceUnsupported("Spanish")) {
            try unsupported.start(language: "es")
        }
        #expect(!unsupportedSession.started && unsupportedEngine.starts == 0)

        let denied = OnDeviceSpeechRecognizer(
            readAuthStatus: { .denied },
            makeSession: { _ in FakeSpeechSession() },
            makeEngine: { FakeSpeechAudioEngine() }
        )
        #expect(throws: OnDeviceSpeechError.permissionDenied) {
            try denied.start(language: "en")
        }

        // 2. Streams partials while held and uses final when received in time, releasing engine and session.
        let sess1 = FakeSpeechSession()
        let eng1 = FakeSpeechAudioEngine()
        let rec1 = OnDeviceSpeechRecognizer(
            finalTimeout: 0.5,
            readAuthStatus: { .authorized },
            makeSession: { _ in sess1 },
            makeEngine: { eng1 }
        )
        var partials: [String] = []
        var levels: [Double] = []
        rec1.onPartial = { partials.append($0) }
        rec1.onLevel = { levels.append($0) }

        try rec1.start(language: "en")
        #expect(rec1.running && eng1.isRunning && sess1.started && sess1.usedRequiresOnDeviceRecognition)
        eng1.onBuffer?(sine(440, rate: 48_000, seconds: 0.1, amp: 0.4))
        sess1.onPartial?("click Wi")
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(partials == ["click Wi"])
        #expect(sess1.appendedBuffers == 1 && !levels.isEmpty)

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 20_000_000)
            sess1.onFinal?("click Wi-Fi")
        }
        let final1 = await rec1.stop()
        #expect(final1 == "click Wi-Fi")
        #expect(!rec1.running && !eng1.isRunning && eng1.stops == 1 && sess1.ended && sess1.released)

        // 3. If final result stalls past finalTimeout (~1s in prod, 0.08s in test), returns best partial and tears down.
        let sess2 = FakeSpeechSession()
        let eng2 = FakeSpeechAudioEngine()
        let rec2 = OnDeviceSpeechRecognizer(
            finalTimeout: 0.08,
            readAuthStatus: { .authorized },
            makeSession: { _ in sess2 },
            makeEngine: { eng2 }
        )
        try rec2.start(language: "en")
        sess2.onPartial?("open System Settings")
        try await Task.sleep(nanoseconds: 30_000_000)
        let fallback = await rec2.stop()
        #expect(fallback == "open System Settings")
        #expect(!rec2.running && !eng2.isRunning && sess2.ended && sess2.released)
    }

    @Test @MainActor func spokenTranscriptSendsTypedCommandWithPointerAndZeroAudio() throws {
        let overlay = OverlayController()
        let session = ClientSession(config: SessionConfig(), overlay: overlay)
        session.readPointer = { CGPoint(x: 132.4, y: 74.6) }

        var sent: [Envelope] = []
        session.connection.sentTap = { sent.append($0) }

        session.sendSpokenText("click")
        #expect(session.connection.sentFrames == 0)
        #expect(sent.count == 1)
        let env = try #require(sent.first)
        #expect(env.type == EventType.inputTextAppend)
        let payload = try env.payload(InputTextAppend.self)
        #expect(payload.text == "click")
        #expect(payload.pointer == ClientState.Point(x: 132, y: 75))
        #expect(payload.spoken == true)
        #expect(payload.replay == nil)
    }
}
