import Foundation
import SwoopdropCore
import Testing
@testable import SwoopdropApp

private func step(_ id: String, _ line: String) -> Step {
    Step(id: id, line: line, text: line, status: .done)
}

@Test func aRestartedBrainStartsANewRecordForTheSameTaskID() {
    var tasks: [TaskRecord] = []
    let first = Date(timeIntervalSince1970: 1000)
    TaskBook.update(TaskUpdated(taskID: "1", state: "active", title: "open Google Chrome"), session: "s_a", mode: "background", in: &tasks, now: first)
    TaskBook.record(step("c_000000000001", "press cmd+space"), session: "s_a", in: &tasks)
    TaskBook.update(TaskUpdated(taskID: "1", state: "done", title: "open Google Chrome"), session: "s_a", mode: "background", in: &tasks, now: first.addingTimeInterval(5))

    // The brain restarts: task "1" and command c_000000000001 again.
    let second = Date(timeIntervalSince1970: 2000)
    TaskBook.update(TaskUpdated(taskID: "1", state: "active", title: "search YouTube"), session: "s_b", mode: "drive", in: &tasks, now: second)
    TaskBook.record(step("c_000000000001", "click 10 10"), session: "s_b", in: &tasks)
    TaskBook.update(TaskUpdated(taskID: "1", state: "done", title: "search YouTube"), session: "s_b", mode: "drive", in: &tasks, now: second.addingTimeInterval(3))

    #expect(tasks.count == 2)
    let new = tasks[0], old = tasks[1]
    #expect(new.id != old.id)
    #expect(new.title == "search YouTube" && new.mode == "drive" && new.started == second)
    #expect(new.ended == second.addingTimeInterval(3))
    #expect(new.steps.map(\.line) == ["click 10 10"])
    #expect(old.title == "open Google Chrome" && old.mode == "background" && old.started == first)
    #expect(old.ended == first.addingTimeInterval(5))
    #expect(old.steps.map(\.line) == ["press cmd+space"])
}

@Test func stepsAndClocksIgnoreStaleRecordsFromHistory() {
    // An older record (raw task id, no run) left "active" when the app quit.
    var tasks = [TaskRecord(id: "1", title: "old", state: "active", started: Date(timeIntervalSince1970: 0), mode: "background",
                            steps: [step("c_000000000001", "press cmd+space")])]
    TaskBook.record(step("c_000000000001", "type x"), session: "s_b", in: &tasks)
    #expect(tasks[0].steps.map(\.line) == ["press cmd+space"])
    #expect(TaskBook.stepIndex(cmd: "c_000000000001", session: "s_b", in: tasks) == nil)

    TaskBook.update(TaskUpdated(taskID: "1", state: "active", title: "new"), session: "s_b", mode: "drive", in: &tasks)
    TaskBook.record(step("c_000000000001", "type x"), session: "s_b", in: &tasks)
    #expect(tasks.count == 2)
    #expect(tasks[0].steps.map(\.line) == ["type x"])
    #expect(tasks[1].steps.map(\.line) == ["press cmd+space"])
    #expect(TaskBook.stepIndex(cmd: "c_000000000001", session: "s_b", in: tasks)! == (0, 0))
}

@Test func olderHistoryFilesStillLoad() throws {
    let json = """
    [{"id":"2","title":"open Google Chrome","state":"done","started":700000000,"ended":700000010,"mode":"background","notes":[],
      "steps":[{"id":"c_000000000001","line":"press cmd+space","text":"Pressed cmd+space","status":"done","ok":true,"via":"pid-events"}]}]
    """
    let tasks = try JSONDecoder().decode([TaskRecord].self, from: Data(json.utf8))
    #expect(tasks.count == 1 && tasks[0].id == "2" && tasks[0].run == nil && tasks[0].steps.count == 1)
}

@Test func failedOrUndeliveredClicksNeverReadClicked() {
    #expect(Step.words(for: "click 10 20", ok: false, via: "none") != "Clicked")
    #expect(Step.words(for: "click 10 20", ok: false, via: "pid-events") != "Clicked")
    #expect(Step.words(for: "click 10 20", ok: true, via: "none") != "Clicked")
    #expect(Step.words(for: "double 10 20", ok: false, via: "none") != "Double-clicked")
    #expect(Step.words(for: "press #2", ok: false, via: "none") != "Pressed")
    #expect(Step.words(for: "click 10 20", ok: true, via: "ax-press") == "Clicked")
    #expect(Step.words(for: "click 10 20", ok: true, via: "dry-run") == "Clicked")
}

@Test func applyClockMarksStepFailedWhenVerificationFails() {
    var tasks: [TaskRecord] = []
    TaskBook.update(TaskUpdated(taskID: "1", state: "active", title: "click tab"), session: "s_1", mode: "background", in: &tasks)
    let initial = Step(
        id: "c_000000000001",
        line: "click 125 19",
        text: Step.words(for: "click 125 19", ok: true, via: "pid-events"),
        status: .done,
        ok: true,
        via: "pid-events"
    )
    TaskBook.record(initial, session: "s_1", in: &tasks)
    #expect(tasks[0].steps[0].status == .done && tasks[0].steps[0].text == "Clicked")

    let applied = TaskBook.applyClock(ClockReport(cmdID: "c_000000000001", app: nil, ok: false), session: "s_1", in: &tasks)
    #expect(applied)
    #expect(tasks[0].steps[0].ok == false)
    #expect(tasks[0].steps[0].status == .failed)
    #expect(tasks[0].steps[0].text == "Click failed")
}


@Test func settleGhostsStopsActiveAndQueuedRecordsOnly() {
    let t0 = Date(timeIntervalSince1970: 100)
    let ended = Date(timeIntervalSince1970: 160)
    let tasks = [
        TaskRecord(id: "a", title: "ghost", state: "active", started: t0, mode: "drive"),
        TaskRecord(id: "q", title: "waiting", state: "queued", started: t0, mode: "drive"),
        TaskRecord(id: "d", title: "finished", state: "done", started: t0, ended: ended, mode: "drive"),
        TaskRecord(id: "s", title: "halted", state: "stopped", started: t0, ended: ended, mode: "drive"),
    ]
    let out = TaskBook.settleGhosts(tasks)
    #expect(out.map(\.state) == ["stopped", "stopped", "done", "stopped"])
    #expect(out[0].ended == t0 && out[1].ended == t0)
    #expect(out[2].ended == ended && out[3].ended == ended)
    #expect(out[0].duration == 0)
    #expect(TaskBook.settleGhosts(out) == out)
}
