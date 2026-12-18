import Testing
@testable import SwoopdropCore

struct DoubleTapDetectorTests {
    let ctrl = ModifierSnapshot(control: true)
    let none = ModifierSnapshot()

    @Test func twoQuickTapsFire() {
        let d = DoubleTapDetector(modifier: .control)
        #expect(!d.feed(ctrl, at: 0.00))
        #expect(!d.feed(none, at: 0.08))
        #expect(!d.feed(ctrl, at: 0.20))
        #expect(d.feed(none, at: 0.28))
    }

    @Test func slowSecondTapDoesNotFire() {
        let d = DoubleTapDetector(modifier: .control)
        _ = d.feed(ctrl, at: 0.00); _ = d.feed(none, at: 0.08)
        #expect(!d.feed(ctrl, at: 0.90))
        #expect(!d.feed(none, at: 0.98))
    }

    @Test func heldKeyDoesNotCountAsATap() {
        let d = DoubleTapDetector(modifier: .control)
        _ = d.feed(ctrl, at: 0.00)
        #expect(!d.feed(none, at: 0.80))
        _ = d.feed(ctrl, at: 0.90)
        #expect(!d.feed(none, at: 0.98))
    }

    @Test func otherKeyBetweenTapsResets() {
        let d = DoubleTapDetector(modifier: .control)
        _ = d.feed(ctrl, at: 0.00); _ = d.feed(none, at: 0.08)
        d.otherInput()
        _ = d.feed(ctrl, at: 0.15)
        #expect(!d.feed(none, at: 0.22))
    }

    @Test func chordWithAnotherModifierDoesNotFire() {
        let d = DoubleTapDetector(modifier: .control)
        let chord = ModifierSnapshot(control: true, shift: true)
        _ = d.feed(chord, at: 0.00); _ = d.feed(none, at: 0.08)
        _ = d.feed(chord, at: 0.15)
        #expect(!d.feed(none, at: 0.22))
    }

    @Test func threeTapsFireOnce() {
        let d = DoubleTapDetector(modifier: .control)
        var fired = 0
        for (i, down) in [true, false, true, false, true, false].enumerated() {
            if d.feed(down ? ctrl : none, at: Double(i) * 0.07) { fired += 1 }
        }
        #expect(fired == 1)
    }

    @Test func otherModifierIsIgnored() {
        let d = DoubleTapDetector(modifier: .control)
        let opt = ModifierSnapshot(option: true)
        _ = d.feed(opt, at: 0.00); _ = d.feed(none, at: 0.08)
        _ = d.feed(opt, at: 0.15)
        #expect(!d.feed(none, at: 0.22))
    }
}
