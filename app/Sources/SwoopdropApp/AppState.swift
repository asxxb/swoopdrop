import AppKit
import AVFoundation
import Combine
import SwoopdropClient
import SwoopdropCore
import Security
import Speech

/// One executed line and its six clocks (ms), for the popover and History.
struct Step: Identifiable, Codable, Equatable {
    enum Status: String, Codable { case done, active, waiting, todo, failed }
    var id: String  // cmd_id
    var line: String
    var text: String  // plain words: "Typed \"Jev\""
    var status: Status
    var ok = true
    var via = ""
    var see: Double?, send: Double?, think: Double?, act: Double?, app: Double?, check: Double?
    var waitedMs: Double?  // confirmation wait inside Act
    var totalMs: Double { [see, send, think, act, app, check].compactMap { $0 }.reduce(0, +) }
}

struct TaskRecord: Identifiable, Codable, Equatable {
    /// A UUID the app assigns when it first sees the task. Older history.json
    /// records kept the brain's task id here; they still load.
    var id: String
    /// "<brain session>/<task id>": the brain numbers tasks from 1 in every
    /// session, so the raw task id is not unique. Nil in older records.
    var run: String?
    var title: String
    var state: String  // active | queued | done | stopped
    var started: Date
    var ended: Date?
    var mode: String
    var notes: [String] = []
    var steps: [Step] = []
    var duration: Double { (ended ?? Date()).timeIntervalSince(started) }
    var landed: Bool { state == "done" }
}

/// A request waiting for the brain. A string literal is a typed request.
struct PendingText: Equatable, ExpressibleByStringLiteral {
    var text: String
    var replay = false
    var pointer: ClientState.Point? = nil
    var spoken = false
    init(text: String, replay: Bool = false, pointer: ClientState.Point? = nil, spoken: Bool = false) {
        self.text = text
        self.replay = replay
        self.pointer = pointer
        self.spoken = spoken
    }
    init(stringLiteral value: String) { self.init(text: value) }
}

/// History bookkeeping: brain events land on the record of their own run.
enum TaskBook {
    static func run(session: String?, task: String) -> String { "\(session ?? "")/\(task)" }

    /// Settles records left `active` or `queued` when the app last quit.
    static func settleGhosts(_ tasks: [TaskRecord]) -> [TaskRecord] {
        tasks.map { task in
            guard task.state == "active" || task.state == "queued" else { return task }
            var settled = task
            settled.state = "stopped"
            settled.ended = settled.ended ?? settled.started
            return settled
        }
    }

    /// Applies a task update; a task first seen gets a new record (fresh
    /// UUID, start time and mode) even when an older run had the same task id.
    static func update(_ t: TaskUpdated, session: String?, mode: String, in tasks: inout [TaskRecord], now: Date = Date()) {
        let key = run(session: session, task: t.task_id)
        if let i = tasks.firstIndex(where: { $0.run == key }) {
            tasks[i].state = t.state
            tasks[i].title = t.title
            if let n = t.notes { tasks[i].notes = n }
            if t.state == "done" || t.state == "stopped" { tasks[i].ended = tasks[i].ended ?? now }
        } else {
            let ended: Date? = t.state == "done" || t.state == "stopped" ? now : nil
            tasks.insert(TaskRecord(id: UUID().uuidString, run: key, title: t.title, state: t.state, started: now, ended: ended,
                                    mode: mode, notes: t.notes ?? []), at: 0)
        }
    }

    /// The active task of this session (never a stale record from history).
    static func activeIndex(session: String?, in tasks: [TaskRecord]) -> Int? {
        let prefix = run(session: session, task: "")
        return tasks.firstIndex { $0.state == "active" && ($0.run?.hasPrefix(prefix) ?? false) }
    }

    /// Records a finished command as a step of the active task, matching
    /// command ids within that record only.
    static func record(_ step: Step, session: String?, in tasks: inout [TaskRecord]) {
        guard let i = activeIndex(session: session, in: tasks) else { return }
        if let j = tasks[i].steps.firstIndex(where: { $0.id == step.id }) { tasks[i].steps[j] = step } else { tasks[i].steps.append(step) }
    }

    /// The step a clock report belongs to: command ids restart with each
    /// brain session, so only this session's records are searched.
    static func stepIndex(cmd: String, session: String?, in tasks: [TaskRecord]) -> (Int, Int)? {
        let prefix = run(session: session, task: "")
        for i in tasks.indices where tasks[i].run?.hasPrefix(prefix) ?? false {
            if let j = tasks[i].steps.firstIndex(where: { $0.id == cmd }) { return (i, j) }
        }
        return nil
    }

    /// Applies clock timings and post-action verification outcome (`ok == false`
    /// marks the step `.failed` and rewrites its text away from "Clicked").
    static func applyClock(_ c: ClockReport, session: String?, in tasks: inout [TaskRecord]) -> Bool {
        guard let (i, j) = stepIndex(cmd: c.cmd_id, session: session, in: tasks) else { return false }
        tasks[i].steps[j].see = c.obs
        tasks[i].steps[j].send = c.net
        tasks[i].steps[j].think = c.inf
        tasks[i].steps[j].act = c.disp
        tasks[i].steps[j].app = c.app
        tasks[i].steps[j].check = c.fb
        if c.ok == false {
            tasks[i].steps[j].ok = false
            tasks[i].steps[j].status = .failed
            tasks[i].steps[j].text = Step.words(for: tasks[i].steps[j].line, ok: false, via: tasks[i].steps[j].via)
        }
        return true
    }
}

enum ConnectionStatus: Equatable { case off, connecting, connected, unreachable(String) }

/// App-wide state. Settings persist in UserDefaults, history in Application
/// Support, API keys in the Keychain (never in files).
final class AppState: ObservableObject {
    /// Where settings persist. `--self-test` swaps in a throwaway suite before
    /// `shared` is first touched, so a test never changes the user's settings.
    /// Only the app's entry points set it. Tests pass their own store to
    /// `init(store:)` instead: tests run in parallel, and one that swapped this
    /// global changed the settings another test's AppState read.
    static var store = UserDefaults.standard
    /// Where task memory lives; `--self-test` points it at its own folder.
    static var memoryDirectory = MemoryStore.defaultDirectory
    static let shared = AppState(memory: MemoryStore(directory: memoryDirectory))

    @Published var mode: InputMode {
        didSet {
            defaults.set(mode.rawValue, forKey: "mode")
            if mode != oldValue, let active = session {
                active.close()
                session = nil
                status = .off
            }
        }
    }
    @Published var brainURL: String { didSet { defaults.set(brainURL, forKey: "brainURL") } }
    @Published var baseURL: String { didSet { defaults.set(baseURL, forKey: "baseURL") } }
    @Published var model: String { didSet { defaults.set(model, forKey: "model") } }
    @Published var demoMode: Bool { didSet { defaults.set(demoMode, forKey: "demoMode") } }
    @Published var useAgy: Bool { didSet { defaults.set(useAgy, forKey: "useAgy") } }
    @Published var useOpencode: Bool { didSet { defaults.set(useOpencode, forKey: "useOpencode") } }
    @Published var wakeGesture: WakeGesture {
        didSet {
            defaults.set(wakeGesture.rawValue, forKey: "wakeGesture")
            wakeGestureChanged?()
        }
    }
    /// Set by the app delegate: restarts the activation tap when the setting changes.
    var wakeGestureChanged: (() -> Void)?
    /// Why the double-tap gesture isn't working (for example Accessibility not granted).
    @Published var wakeGestureNote: String?
    /// Opt-in "Hey Soup" wake word. Off by default; needs the always-on microphone.
    @Published var wakeWord: Bool {
        didSet {
            defaults.set(wakeWord, forKey: "wakeWord")
            applyWakeWord()
        }
    }
    /// Why the wake word isn't listening (for example a permission is missing).
    @Published var wakeWordNote: String?
    var wakeListener: WakeListener?
    @Published var keepRunLogs: Bool {
        didSet {
            defaults.set(keepRunLogs, forKey: "keepRunLogs")
            brainSettingsChanged()  // the brain reads --runs-dir when it starts
        }
    }
    @Published var holdToTalk: Bool {
        didSet {
            defaults.set(holdToTalk, forKey: "holdToTalk")
            shortcutsChanged?()
        }
    }
    // Hands-free listening (started by the wake gesture): ends by itself after silence.
    var silenceTimer: Timer?
    var listenStartedAt = Date()
    var lastPartialAt: Date?
    @Published var agyStatus: AgyStatus = .unknown
    @Published var agyQuota: [AgyQuota] = []
    var agyUsageTimer: Timer?
    var agyLogin: AgyLogin?
    var agyLoginURL: URL?
    @Published var availableModels: [String] = []
    @Published var modelsStatus: String?
    @Published var fetchingModels = false
    @Published var driveConsent: Bool { didSet { defaults.set(driveConsent, forKey: "driveConsent"); if !driveConsent && mode == .drive { mode = .background } } }
    /// Ask before sending, deleting, paying or entering credentials (default
    /// on). Off: Swoopdrop never asks. Sent to the brain in session.create.
    @Published var confirmRisky: Bool { didSet { defaults.set(confirmRisky, forKey: "confirmRisky"); captureChanged(oldValue != confirmRisky) } }
    @Published var countdown: Int {
        didSet {
            let clamped = min(10, max(1, countdown))
            if clamped != countdown {
                countdown = clamped
                return
            }
            defaults.set(countdown, forKey: "countdown")
            session?.confirmCountdown = Double(countdown)
        }
    }
    @Published var showBuddy: Bool { didSet { defaults.set(showBuddy, forKey: "showBuddy"); overlay.model.visible = showBuddy } }
    @Published var followCursor: Bool { didSet { defaults.set(followCursor, forKey: "followCursor"); overlay.model.followPointer = followCursor } }
    @Published var speed: Double { didSet { defaults.set(speed, forKey: "speed") } }
    @Published var letModelSeeSwoopdrop: Bool { didSet { defaults.set(letModelSeeSwoopdrop, forKey: "seeSwoopdrop") } }
    /// Drawings (Settings > General): the model may draw on screen, sees its
    /// own drawings in the frames (on by default, so it can check them), and
    /// the companion glides at this speed.
    @Published var drawingOn: Bool {
        didSet { defaults.set(drawingOn, forKey: "drawingOn"); overlay.drawing.store.setPaused(!drawingOn) }
    }
    @Published var drawingsVisible: Bool {
        didSet {
            defaults.set(drawingsVisible, forKey: "drawingsVisible")
            overlay.drawing.setVisibleToModel(drawingsVisible)
            captureChanged(oldValue != drawingsVisible)
        }
    }
    @Published var cursorSpeed: Theme.Buddy.Speed {
        didSet { defaults.set(cursorSpeed.rawValue, forKey: "cursorSpeed"); Theme.Buddy.speed = cursorSpeed }
    }
    @Published var onboarded: Bool { didSet { defaults.set(onboarded, forKey: "onboarded") } }
    /// `screen` (default): the whole display goes to the model. `app`: Private
    /// mode, only `privateApp`'s windows.
    @Published var captureMode: CaptureMode { didSet { defaults.set(captureMode.rawValue, forKey: "captureMode"); captureChanged(oldValue != captureMode) } }
    @Published var privateApp: String { didSet { defaults.set(privateApp, forKey: "privateApp"); captureChanged(oldValue != privateApp && captureMode == .app) } }
    /// The companies the user accepted in the disclosure (what Swoopdrop
    /// sends, and to whom). Stored as a set, so turning Live on or switching
    /// the model to a company not in it asks again before any frame or audio
    /// goes there.
    @Published var consent: Disclosure.Consent {
        didSet { defaults.set(consent.stored, forKey: "disclosureRecipients") }
    }
    /// Who receives data right now.
    var shownRecipients: [String] { recipients }
    /// Accepted, and the acceptance covers everyone who would receive data now.
    /// No frame is sent before this (connect() waits for it).
    var disclosureAccepted: Bool { consent.covers(shownRecipients) }
    /// Set when something wanted to connect before the disclosure was accepted.
    @Published var needsDisclosure = false
    /// Shows the disclosure window (set by the app delegate).
    var showDisclosure: () -> Void = {}

    @Published var autoStartBrain: Bool { didSet { defaults.set(autoStartBrain, forKey: "autoStartBrain") } }
    /// Spoken language, ISO 639-1 ("" = detect).
    @Published var voiceLanguage: String { didSet { defaults.set(voiceLanguage, forKey: "voiceLanguage") } }
    /// How much pointer motion counts as "you took control" in Drive and Dry-run.
    @Published var pointerTolerance: PointerTolerance {
        didSet {
            defaults.set(pointerTolerance.rawValue, forKey: "pointerTolerance")
            if pointerTolerance != oldValue, session != nil { connect() }  // the input tap reads it at session start
        }
    }

    // Spoken replies (Settings > Voice). Applied to the next session.
    @Published var voiceOn: Bool { didSet { defaults.set(voiceOn, forKey: "voiceOn"); speechChanged() } }
    @Published var voiceName: String { didSet { defaults.set(voiceName, forKey: "voiceName"); speechChanged() } }
    @Published var voiceRate: Double { didSet { defaults.set(voiceRate, forKey: "voiceRate"); speechChanged() } }

    var speechSettings: SpeechSettings {
        SpeechSettings(enabled: voiceOn, voice: voiceName.isEmpty ? nil : voiceName, rate: voiceRate)
    }

    /// The running session keeps its engine; swap it for the new settings.
    func speechChanged() {
        session?.setSpeech(speechSettings)
    }

    /// "Play a test reply" (onboarding and Settings > Voice): one fixed line in
    /// the picked voice on this Mac. No microphone, no brain.
    static let testReplyText = "Hi, I'm Swoopdrop. Hold the talk keys and tell me what to do."
    var testVoice: SpeechEngine?

    func playTestReply(_ text: String = AppState.testReplyText) {
        testVoice?.stop()
        var s = speechSettings
        s.enabled = true
        testVoice = Speech.make(s)
        testVoice?.speak(text)
    }

    /// Opens onboarding again (Settings > General). Set by the app delegate.
    var runOnboarding: () -> Void = {}

    /// Shortcuts, microphone and memory (one JSON value in UserDefaults).
    @Published var companion: CompanionSettings {
        didSet {
            companion.save(to: defaults)
            if companion.talk != oldValue.talk || companion.stop != oldValue.stop || companion.open != oldValue.open {
                shortcutsChanged?()
            }
            if companion.memoryEnabled != oldValue.memoryEnabled { sendMemory() }
        }
    }
    /// Set by the app delegate: re-register the global shortcuts.
    var shortcutsChanged: (() -> Void)?
    /// A shortcut another app or macOS already holds, in plain words.
    @Published var shortcutNote: String?
    /// Why the open shortcut does not work on this Mac (set when shortcuts
    /// are registered); nil when it works. Settings and onboarding show it.
    @Published var openShortcutNote: String?
    /// The open shortcut, only when it works on this Mac.
    var workingOpenShortcut: Shortcut? { openShortcutNote == nil ? companion.open : nil }
    /// Set on the launch where a saved ⌃Space was changed to ⌃⇧Space.
    @Published var talkMovedNote: String?
    /// The latest answer Swoopdrop gave in words (Copy / Insert).
    @Published var answer: String?
    @Published var answerNote: String?
    let memory: MemoryStore
    let loginItem: LaunchAtLogin
    let microphones: AudioInputListing
    var pasteboard: PasteboardWriting = SystemPasteboard()

    @Published var status: ConnectionStatus = .off
    @Published var label: BuddyState = .idle
    @Published var tasks: [TaskRecord] = []
    @Published var draft = ""
    @Published var listening = false
    /// One line about the brain: who runs it, or what went wrong, in plain words.
    @Published var brainNote: String?
    /// The first-run dry run: nil = not run, else what happened.
    @Published var demo: DemoState = .idle

    enum DemoState: Equatable { case idle, running, done(planned: Int, said: String), failed(String) }

    let defaults: UserDefaults
    let overlay = OverlayController()
    let brain = BrainProcess()
    /// Keychain read for the brain we start; `--self-test` reads nothing.
    var brainKeys: ([String]) -> [String: String] = { KeychainStore.keys(for: $0) }
    /// Is a key saved for this account (existence only); `--shot` answers without the Keychain.
    var keyIsSaved: (String) -> Bool = { AppState.keyPresence.has($0) }
    /// Remembered for a few seconds: the popover's model card asks on every redraw.
    static let keyPresence = KeyPresence(lookup: { KeychainStore.has(account: $0) })
    /// `--self-test` sessions: no screen capture (plain gray frames instead),
    /// no input tap, no Drop flight and no voice, so its dry run asks for no
    /// permission, records nothing, draws nothing on screen and stays silent.
    var quietSessions = false
    var pendingText: [PendingText] = []
    var heardPending: [String: (text: String, pointer: CGPoint)] = [:]
    var forcedMode: InputMode?
    var session: ClientSession?
    lazy var speechRecognizer: SpeechTranscribing = OnDeviceSpeechRecognizer()
    var speechPermission = SpeechRecognitionPermission()
    var speechLogSink: ((String) -> Void)?
    var readPointer: () -> CGPoint = { Displays.pointer }
    var confirmStarted: [String: Date] = [:]
    /// The brain session task and command ids belong to (set on connect).
    var brainSession: String?

    /// `store`: where settings persist (default: `AppState.store`, read once here).
    init(store: UserDefaults = AppState.store, memory: MemoryStore = MemoryStore(),
         loginItem: LaunchAtLogin = LaunchAtLogin(), microphones: AudioInputListing = CoreAudioInputs()) {
        self.defaults = store
        self.memory = memory
        self.loginItem = loginItem
        self.microphones = microphones
        let d = store
        // Not ⌃Space on a Mac where macOS switches the input source on it: the
        // default, and a saved ⌃Space once (the popover says so). Sample and
        // self-test settings keep the plain default.
        var talkMoved = false
        if d === UserDefaults.standard {
            let loaded = CompanionSettings.load(from: d, symbolicHotKeys: AppState.symbolicHotKeys,
                                                keyboardSources: AppState.keyboardSources)
            companion = loaded.settings
            talkMoved = loaded.moved
        } else {
            companion = CompanionSettings.load(from: d)
        }
        mode = InputMode(rawValue: d.string(forKey: "mode") ?? "") ?? .background
        brainURL = d.string(forKey: "brainURL") ?? Swoopdrop.defaultBrainURL
        demoMode = d.object(forKey: "demoMode") as? Bool ?? (d.string(forKey: "provider") == "Demo")
        useAgy = d.bool(forKey: "useAgy")
        useOpencode = d.bool(forKey: "useOpencode")
        wakeGesture = WakeGesture(rawValue: d.string(forKey: "wakeGesture") ?? "") ?? .default
        keepRunLogs = d.object(forKey: "keepRunLogs") as? Bool ?? false
        holdToTalk = d.object(forKey: "holdToTalk") as? Bool ?? false
        wakeWord = d.object(forKey: "wakeWord") as? Bool ?? false
        baseURL = d.string(forKey: "baseURL") ?? BrainLaunch.defaultBaseURL
        model = d.string(forKey: "model") ?? BrainLaunch.fallbackModel
        driveConsent = d.bool(forKey: "driveConsent")
        confirmRisky = d.object(forKey: "confirmRisky") as? Bool ?? true
        let storedCountdown = d.object(forKey: "countdown") as? Int ?? 3
        countdown = min(10, max(1, storedCountdown))
        showBuddy = d.object(forKey: "showBuddy") as? Bool ?? true
        followCursor = d.object(forKey: "followCursor") as? Bool ?? true
        speed = d.object(forKey: "speed") as? Double ?? 0.5
        letModelSeeSwoopdrop = d.bool(forKey: "seeSwoopdrop")
        drawingOn = d.object(forKey: "drawingOn") as? Bool ?? true
        drawingsVisible = d.object(forKey: "drawingsVisible") as? Bool ?? true
        cursorSpeed = Theme.Buddy.Speed(rawValue: d.string(forKey: "cursorSpeed") ?? "") ?? .normal
        onboarded = d.bool(forKey: "onboarded")
        captureMode = CaptureMode(rawValue: d.string(forKey: "captureMode") ?? "") ?? .defaultMode
        privateApp = d.string(forKey: "privateApp") ?? ""
        consent = Disclosure.Consent()
        autoStartBrain = d.object(forKey: "autoStartBrain") as? Bool ?? true
        voiceLanguage = d.string(forKey: "voiceLanguage") ?? ""
        // Answers are written on screen; speaking them is opt-in (off until turned on).
        voiceOn = d.object(forKey: "voiceOn") as? Bool ?? false
        voiceName = d.string(forKey: "voiceName") ?? ""
        voiceRate = d.object(forKey: "voiceRate") as? Double ?? 0.5
        pointerTolerance = PointerTolerance(rawValue: d.string(forKey: "pointerTolerance") ?? "") ?? .standard
        tasks = TaskBook.settleGhosts(HistoryStore.load())
        consent = Disclosure.Consent.load(stored: d.stringArray(forKey: "disclosureRecipients"),
                                          legacyAccepted: d.bool(forKey: "disclosureAccepted"),
                                          legacyRecipients: { self.recipients })
        if d.object(forKey: "disclosureAccepted") != nil {
            d.set(consent.stored, forKey: "disclosureRecipients")
            d.removeObject(forKey: "disclosureAccepted")
        }
        if talkMoved { talkMovedNote = SystemShortcuts.movedNote() }
        Theme.Buddy.speed = cursorSpeed  // didSet does not run in init
        overlay.drawing.setVisibleToModel(drawingsVisible)
        if !drawingOn { overlay.drawing.store.setPaused(true) }
    }

    /// macOS's own shortcut table and enabled keyboards (read-only preferences).
    static var symbolicHotKeys: [String: Any]? {
        UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
    }
    static var keyboardSources: Int {
        SystemShortcuts.keyboardSources(
            UserDefaults(suiteName: "com.apple.HIToolbox")?.array(forKey: "AppleEnabledInputSources") as? [[String: Any]])
    }

    var providerSpec: String { BrainLaunch.spec(model: model, demo: demoMode, agy: useAgy, opencode: useOpencode) }

    /// Voice, decider, and run-log flags for the brain we start (a brain someone else runs keeps its own).
    var brainArguments: [String] {
        var args = BrainLaunch.Voice(language: voiceLanguage).serveArguments
            + BrainLaunch.deciderArguments(agy: useAgy, opencode: useOpencode)
        if keepRunLogs { args += ["--runs-dir", AppState.runsDirectory.path] }
        return args
    }

    static var runsDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Swoopdrop/runs", isDirectory: true)
    }

    /// Deletes every run log. The brain keeps its current file open, so it restarts
    /// (when logging is on) and opens a new one. Returns how many files were removed.
    @discardableResult
    func deleteRunLogs() -> Int {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: AppState.runsDirectory, includingPropertiesForKeys: nil)) ?? []
        var removed = 0
        for f in files where f.pathExtension == "jsonl" {
            if (try? fm.removeItem(at: f)) != nil { removed += 1 }
        }
        if keepRunLogs, brain.running {
            DispatchQueue.global().async { [self] in
                brain.stop()
                DispatchQueue.main.async { self.connect() }
            }
        }
        return removed
    }

    // MARK: - What leaves the Mac

    /// Who receives data: Google when using AGY, OpenCode Zen when using OpenCode, or the configured endpoint when remote.
    var recipients: [String] {
        Disclosure.recipients(baseURL: baseURL, demo: demoMode, agy: useAgy, opencode: useOpencode)
    }

    var disclosureText: String {
        Disclosure.firstRun(recipients: shownRecipients, memoryOn: companion.memoryEnabled)
    }

    /// The app Private mode shares, nil when none is picked.
    var sharedApp: String? { privateApp.isEmpty ? nil : privateApp }

    var menuBarActivity: MenuBarActivity {
        MenuBarActivity(label: status == .connected ? label : .idle, microphoneOpen: listening)
    }

    /// The streaming indicator line, while connected.
    var sendingText: String {
        Disclosure.indicator(capture: captureMode, targetApp: sharedApp, recipients: recipients,
                             active: menuBarActivity.isActive)
    }

    /// Apps Private mode can share: running apps with a Dock icon, not Swoopdrop.
    static func shareableApps() -> [String] {
        let own = ProcessInfo.processInfo.processIdentifier
        let names = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own }
            .compactMap(\.localizedName)
        return Array(Set(names)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// A capture change takes effect on a fresh session.
    func captureChanged(_ changed: Bool) {
        guard changed, session != nil else { return }
        connect()
    }

    func acceptDisclosure() {
        let wanted = needsDisclosure  // something tried to connect before
        consent.accept(shownRecipients)
        needsDisclosure = false
        if wanted || !pendingText.isEmpty || demo == .running {
            connect()
        }
    }

    /// Shown under the disclosure when it comes back: the companies added
    /// since the user last agreed (nil on the first run).
    var disclosureNewLine: String? {
        consent.accepted == nil ? nil : Disclosure.newRecipientsLine(consent.unaccepted(shownRecipients))
    }

    var menuBarTitle: String {
        Disclosure.menuBarTitle(capture: captureMode, targetApp: sharedApp, recipients: recipients,
                                active: menuBarActivity.isActive)
    }

    /// What the session gets: Demo forces dry run whatever the mode switch says.
    var effectiveMode: InputMode {
        BrainLaunch.effectiveMode(requested: forcedMode ?? mode, demo: demoMode, driveConsent: driveConsent)
    }

    /// Single Keychain account handed to the brain for both planner and STT.
    var keyAccountsForBrain: [String] { [BrainLaunch.apiKeyAccount] }

    /// What to say when the app uses a brain it did not start.
    var externalBrainNote: String {
        BrainLaunch.externalBrainNote(brainURL: brainURL, keySaved: keyIsSaved(BrainLaunch.apiKeyAccount))
    }

    /// Plain-words check before a real run: does a remote endpoint have a key?
    var missingKey: String? {
        guard ModelChoice.needsRealModel(demo: false, agy: useAgy, opencode: useOpencode, baseURL: baseURL, keySaved: keyIsSaved), !demoMode else { return nil }
        return "\(Disclosure.endpointRecipient(baseURL: baseURL) ?? "This endpoint") needs an API key. Paste it in Settings > Models."
    }

    var current: TaskRecord? { tasks.first { $0.state == "active" } }
    var recent: [TaskRecord] { Array(tasks.filter { $0.state != "active" }.prefix(3)) }

    // MARK: - Session

    private var connectionAttempt = UUID()

    /// Start the local brain if needed (and allowed), then open the session.
    func connect() {
        startAgyUsageUpdates()
        let attempt = UUID()
        connectionAttempt = attempt
        session?.close()
        session = nil
        // Nothing is captured or sent before the user accepted the disclosure.
        guard disclosureAccepted else {
            status = .off
            needsDisclosure = true
            showDisclosure()
            return
        }
        guard let url = BrainLaunch.sessionURL(brainURL) else {
            let why = "Enter a valid ws:// or wss:// address in Settings > Brain."
            status = .unreachable(why)
            brainNote = why
            failPending(why)
            return
        }
        status = .connecting
        guard autoStartBrain, BrainLaunch.localEndpoint(url.absoluteString) != nil else {
            brainNote = brain.running ? nil : externalBrainNote  // keys are never pushed to a brain we did not start
            openSession(at: url)
            return
        }
        brainNote = brain.running ? nil : "Starting the brain"
        let accounts = keyAccountsForBrain
        let read = brainKeys
        let agy = useAgy || useOpencode
        brain.ensure(brainURL: url.absoluteString, providerSpec: providerSpec, baseURL: (demoMode || agy) ? nil : baseURL,
                     arguments: brainArguments, keys: { agy ? [:] : read(accounts) }) { [weak self] outcome in
            // A newer connect() owns the session now; this completion is stale.
            guard let self, self.connectionAttempt == attempt else { return }
            switch outcome {
            case .started:
                self.brainNote = nil
                self.openSession(at: url)
            case .alreadyRunning:
                self.brainNote = self.brain.running ? nil : self.externalBrainNote
                self.openSession(at: url)
            case .failed(let why):
                self.brainNote = why
                self.status = .unreachable(why)
                self.failPending(why)
            }
        }
    }

    /// A key or the model changed: restart the brain we started so it picks them up.
    func brainSettingsChanged() {
        switch BrainLaunch.settingsChange(brainRunning: brain.running, sessionOpen: session != nil) {
        case .nothing:
            return
        case .reconnect:
            connect()  // re-apply the effective mode (Demo = dry run)
        case .restart:
            DispatchQueue.global().async { [self] in
                brain.stop()
                DispatchQueue.main.async { self.connect() }
            }
        }
    }

    /// Applies a provider or model change; replaced in tests to count calls.
    lazy var applyBrainSettings: () -> Void = { [unowned self] in self.brainSettingsChanged() }

    var modelsFetch: (URLRequest) async throws -> (Data, URLResponse) = { req in
        try await URLSession.shared.data(for: req)
    }

    /// Fetch the model list from `<baseURL>/models`, falling back to `BrainLaunch.fallbackModel`.
    func fetchModels() {
        guard let url = BrainLaunch.modelsURL(baseURL: baseURL) else {
            availableModels = []
            modelsStatus = "Invalid base URL; using fallback model '\(BrainLaunch.fallbackModel)'."
            if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { model = BrainLaunch.fallbackModel }
            return
        }
        fetchingModels = true
        modelsStatus = nil
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "GET"
        if let key = KeychainStore.read(account: BrainLaunch.apiKeyAccount), !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let fetcher = modelsFetch
        Task.detached { [weak self] in
            do {
                let (data, resp) = try await fetcher(req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 200
                let list = (200..<300).contains(status) ? BrainLaunch.parseModelsPayload(data) : []
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.fetchingModels = false
                    self.availableModels = list
                    if !(200..<300).contains(status) {
                        self.modelsStatus = "/models returned HTTP \(status); using fallback '\(BrainLaunch.fallbackModel)'."
                    } else if list.isEmpty {
                        self.modelsStatus = "No models returned; using fallback '\(BrainLaunch.fallbackModel)'."
                    } else {
                        self.modelsStatus = nil
                    }
                    if self.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (self.model == BrainLaunch.fallbackModel && !list.isEmpty) {
                        self.model = list.first ?? BrainLaunch.fallbackModel
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.fetchingModels = false
                    self.availableModels = []
                    self.modelsStatus = "Could not fetch /models; using fallback '\(BrainLaunch.fallbackModel)'."
                    if self.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.model = BrainLaunch.fallbackModel
                    }
                }
            }
        }
    }

    /// Leave Demo, AGY, or OpenCode mode and apply configured endpoint settings.
    func useConfiguredModel() {
        guard demoMode || useAgy || useOpencode else { return }
        useOpencode = false
        deactivateAgy(restartBrain: false)
        if demoMode {
            demoMode = false
            if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model == "demo" {
                model = availableModels.first ?? BrainLaunch.fallbackModel
            }
        }
        applyBrainSettings()
    }

    var modelOffer: ModelChoice.Offer? {
        ModelChoice.offer(demo: demoMode, agy: useAgy, opencode: useOpencode, baseURL: baseURL, keySaved: keyIsSaved)
    }

    @discardableResult
    func acceptModelOffer() -> Bool {
        guard modelOffer?.canSwitchToConfigured == true else { return false }
        demoMode = false
        if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model == "demo" {
            model = availableModels.first ?? BrainLaunch.fallbackModel
        }
        brainSettingsChanged()
        if session == nil { connect() }
        return true
    }

    func keySaved() {
        AppState.keyPresence.clear()
        if demoMode {
            demoMode = false
            if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model == "demo" {
                model = availableModels.first ?? BrainLaunch.fallbackModel
            }
        }
        fetchModels()
        brainSettingsChanged()
    }

    func failPending(_ why: String) {
        pendingText.removeAll()
        if demo == .running {
            demo = .failed(why)
            forcedMode = nil  // the next session uses the mode the user picked
        }
    }

    func openSession(at url: URL) {
        session?.close()
        var cfg = SessionConfig()
        cfg.brainURL = url
        cfg.mode = effectiveMode
        cfg.driveConsent = driveConsent
        cfg.captureMode = captureMode
        cfg.targetApp = captureMode == .app ? sharedApp : nil  // Private mode: input and capture stay in that app
        cfg.confirmations = confirmRisky
        cfg.confirmCountdown = Double(countdown)
        cfg.captureEnabled = disclosureAccepted
        cfg.pointerTolerance = pointerTolerance
        cfg.capture.includeOwnWindows = letModelSeeSwoopdrop
        overlay.setVisibleToCapture(letModelSeeSwoopdrop)
        cfg.drawingsVisible = drawingsVisible
        overlay.drawing.setVisibleToModel(drawingsVisible)
        cfg.speech = speechSettings
        if quietSessions {
            cfg.captureEnabled = false
            cfg.blankFrames = true
            cfg.inputTap = false
            cfg.flyToTargets = false
            cfg.speech = nil  // silent: no spoken `say`
        }
        let s = ClientSession(config: cfg, overlay: overlay)
        s.microphoneOpen = listening
        s.events.connected = { [weak self, weak s] created in
            guard let self, let s, self.session === s else { return }
            self.status = .connected
            self.brainSession = created.session
            self.rememberedTaskIDs.removeAll()
            self.sendMemory()  // before any queued request, so its plan gets it
            let queued = self.pendingText
            self.pendingText.removeAll()
            queued.forEach { self.session?.sendText($0.text, replay: $0.replay, pointer: $0.pointer, spoken: $0.spoken) }
        }
        s.events.disconnected = { [weak self, weak s] why in
            // A session we closed on purpose (reconnect, demo) reports late; ignore it.
            guard let self, let s, self.session === s else { return }
            self.status = .unreachable(why)
            self.failPending(why)
        }
        s.events.say = { [weak self] text in
            self?.demoSaid = text
            self?.showAnswer(text)
        }
        s.events.label = { [weak self] l in
            guard let self else { return }
            self.label = MenuBarActivity(label: BuddyState(label: l.label), microphoneOpen: self.listening).displayLabel
        }
        s.events.task = { [weak self] t in self?.taskUpdated(t) }
        s.events.commandDone = { [weak self] c, out in
            if c.line.hasPrefix("type ") { self?.insertFinished(ok: out.ok, dryRun: c.mode == InputMode.dryRun.rawValue) }
            self?.commandDone(c, out)
        }
        s.events.error = { [weak self] e in
            if e.code == "insert" || e.code == "bad_event" { self?.insertFinished(ok: false, dryRun: false) }
        }
        s.events.clock = { [weak self] c in self?.clock(c) }
        s.events.escaped = { [weak self] in self?.cancelListening() }
        s.events.log = { NSLog("Swoopdrop: %@", $0) }
        s.onLocalConfirm = { [weak self] id, ok in
            guard let self, let held = self.heardPending.removeValue(forKey: id) else { return }
            if ok { self.session?.sendSpokenText(held.text, pointer: held.pointer) }
        }
        status = .connecting
        session = s
        s.start()
    }

    /// `replay`: History's "Replay in Dry-run". The title may have been written
    /// by the model or the Live model, so the brain starts it as a model task
    /// (origin "model") and it never becomes a remembered task or preference.
    func ask(_ text: String, replay: Bool = false) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        overlay.model.clearTranscript()
        if let session, status == .connected, disclosureAccepted {
            session.sendText(t, replay: replay)  // also resumes input after a stop
        } else {
            // Sent once the session is up (the brain may take a few seconds to start).
            pendingText.append(PendingText(text: t, replay: replay))
            if status != .connecting { connect() }
        }
        draft = ""
    }

    // MARK: - First-run dry run

    var demoSaid = ""
    var demoTaskID: String?

    /// Onboarding's "Use the Demo model": the scripted model, no key, no network.
    func useDemoModel() {
        deactivateAgy(restartBrain: false)
        useOpencode = false
        demoMode = true
    }

    /// A safe first run: a dry-run session (nothing is posted to any app) with
    /// the picked model, or the scripted Demo model when no key is set.
    func runDemo() {
        if let missing = missingKey {
            demo = .failed(missing + " Or go back and pick the Demo model.")
            return
        }
        demo = .running
        demoInstant = false
        demoSaid = ""
        demoTaskID = nil
        forcedMode = .dryRun
        pendingText = ["Find the most obvious button on screen and say what it does. Dry run: do not change anything."]
        connect()
    }

    /// The first value moment, before any key: an instant command in a dry
    /// run. The brain matches "scroll down" before any model call, so it
    /// works with no model key and makes no network call.
    var demoInstant = false
    static let instantDemoText = "scroll down"

    func runInstantDemo() {
        demo = .running
        demoInstant = true
        demoSaid = ""
        demoTaskID = nil
        forcedMode = .dryRun
        pendingText = [PendingText(text: Self.instantDemoText)]
        connect()
    }

    /// Called from task updates; finishes the demo and returns to the chosen mode.
    func demoProgress(_ t: TaskUpdated) {
        guard demo == .running else { return }
        if demoTaskID == nil { demoTaskID = t.task_id }
        guard t.task_id == demoTaskID, t.state == "done" || t.state == "stopped" else { return }
        let key = TaskBook.run(session: brainSession, task: t.task_id)
        let planned = tasks.first { $0.run == key }?.steps.count ?? 0
        demo = t.state == "done" ? .done(planned: planned, said: demoSaid)
            : .failed(t.notes?.last ?? "The dry run stopped before it finished.")
        forcedMode = nil
        connect()
    }

    func stop() {
        pendingText.removeAll()  // a request still waiting for the brain is dropped too
        cancelListening()
        session?.userStop()
    }

    func cancelListening() {
        overlay.model.clearTranscript()
        let wasListening = listening
        if listening {
            listening = false
            session?.microphoneOpen = false
            overlay.model.setMicLevel(0)
        }
        if overlay.model.state == .listening || overlay.model.state == .thinking {
            overlay.model.set(state: .idle, text: "")
        }
        guard wasListening else { return }
        let rec = speechRecognizer
        Task { @MainActor [weak self] in
            _ = await rec.stop()
            if let self, !self.listening { self.wakeListener?.resume() }
            self?.overlay.model.clearTranscript()
        }
    }

    /// Push to talk: hold ⌃Space. Uses macOS on-device speech recognition;
    /// streams partials locally and sends only the final transcript on release.
    /// Starts or stops the wake-word listener to match the setting and what macOS has allowed.
    /// It never asks for a permission itself: it only runs when both are already granted.
    func applyWakeWord() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.wakeListener?.stop()
            self.wakeListener = nil
            self.wakeWordNote = nil
            guard self.wakeWord else { return }
            guard self.disclosureAccepted else {
                self.wakeWordNote = "Accept the privacy notice first, then turn this off and on again."
                return
            }
            guard SFSpeechRecognizer.authorizationStatus() == .authorized,
                  AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                self.wakeWordNote = "Needs Microphone and Speech Recognition access. Grant both, then turn this off and on again."
                return
            }
            let recognizer = OnDeviceSpeechRecognizer()
            recognizer.deviceID = self.chosenMicrophone
            let listener = WakeListener(recognizer: recognizer)
            listener.language = self.voiceLanguage
            listener.onWake = { [weak self, weak listener] in
                guard let self, let listener else { return }
                self.startListening(handsFree: true)
                if !self.listening { listener.resume() }
            }
            listener.onUnavailable = { [weak self] msg in self?.wakeWordNote = msg }
            self.wakeListener = listener
            listener.start()
        }
    }

    func startListening(handsFree: Bool = false) {
        session?.stopSpeaking()  // the talk shortcut silences Swoopdrop at once
        if let wake = wakeListener, wake.state == .waiting {
            // Never run two recognizers on the microphone: release the wake listener first.
            Task { @MainActor [weak self] in
                await wake.pause()
                self?.startListening(handsFree: handsFree)
                if let self, !self.listening { wake.resume() }
            }
            return
        }
        guard !listening else { return }
        guard disclosureAccepted else { needsDisclosure = true; showDisclosure(); return }
        let authStatus = speechPermission.refreshAndLog(context: "push-to-talk", sink: speechLogSink)
        switch authStatus {
        case .authorized:
            break
        case .notDetermined:
            Task { @MainActor [weak self] in
                guard let self else { return }
                let updated = await self.speechPermission.requestAccessIfNeeded()
                SpeechRecognitionPermission.logStatus(context: "push-to-talk-after-request", status: updated, sink: self.speechLogSink)
                switch updated {
                case .denied:
                    self.overlay.model.showError(OnDeviceSpeechError.permissionDenied.localizedDescription)
                case .restricted:
                    self.overlay.model.showError(OnDeviceSpeechError.restricted.localizedDescription)
                case .authorized, .notDetermined:
                    break
                @unknown default:
                    break
                }
            }
            return
        case .denied:
            overlay.model.showError(OnDeviceSpeechError.permissionDenied.localizedDescription)
            return
        case .restricted:
            overlay.model.showError(OnDeviceSpeechError.restricted.localizedDescription)
            return
        @unknown default:
            overlay.model.showError(OnDeviceSpeechError.unavailable(OnDeviceSpeechRecognizer.languageLabel(for: voiceLanguage)).localizedDescription)
            return
        }
        if session == nil || status != .connected { connect() }
        session?.resumeInput()
        speechRecognizer.onLevel = { [weak self] lv in self?.overlay.model.setMicLevel(lv) }
        speechRecognizer.onPartial = { [weak self] partial in
            self?.overlay.model.transcript(partial)
            if !partial.trimmingCharacters(in: .whitespaces).isEmpty { self?.lastPartialAt = Date() }
        }
        speechRecognizer.onError = { [weak self] msg in
            guard let self, self.listening else { return }
            self.listening = false
            self.session?.microphoneOpen = false
            self.overlay.model.setMicLevel(0)
            self.overlay.model.clearTranscript()
            Task { @MainActor in
                _ = await self.speechRecognizer.stop()
                if !self.listening { self.wakeListener?.resume() }
                self.overlay.model.clearTranscript()
                self.overlay.model.showError(msg)
            }
        }
        speechRecognizer.deviceID = chosenMicrophone
        overlay.model.clearTranscript()
        do {
            try speechRecognizer.start(language: voiceLanguage)
            listening = true
            if handsFree { beginSilenceWatch() }
            session?.microphoneOpen = true
            overlay.model.set(state: .listening)
        } catch {
            overlay.model.clearTranscript()
            overlay.model.showError(error.localizedDescription)
        }
    }

    func stopListening() {
        guard listening else { return }
        endSilenceWatch()
        let pointer = readPointer()
        let pt = ClientState.Point(x: Double(pointer.x).rounded(), y: Double(pointer.y).rounded())
        listening = false
        session?.microphoneOpen = false
        overlay.model.setMicLevel(0)
        overlay.model.set(state: .thinking)
        overlay.model.expireTranscript(within: 1.0)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if !self.listening { self.wakeListener?.resume() } }
            let transcript = await self.speechRecognizer.stop()
            self.overlay.model.clearTranscript()
            let clean = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else {
                self.overlay.model.showError("No speech heard")
                return
            }
            if HeardCheck.looksLikeAddress(clean), self.session != nil, self.status == .connected, self.disclosureAccepted {
                let id = "heard:" + UUID().uuidString
                self.heardPending[id] = (clean, pointer)
                self.overlay.model.requestConfirm(id: id, summary: "Type: “\(clean)”?", countdown: 8)
                return
            }
            if let session = self.session, self.status == .connected, self.disclosureAccepted {
                session.sendSpokenText(clean, pointer: pointer)
            } else {
                self.pendingText.append(PendingText(text: clean, replay: false, pointer: pt, spoken: true))
                if self.status != .connecting { self.connect() }
            }
        }
    }

    /// After a double-tap there is no key to release: stop when the transcript has been
    /// still for 1.2 s, when nothing was said for 8 s, or at 60 s.
    func beginSilenceWatch() {
        silenceTimer?.invalidate()
        listenStartedAt = Date()
        lastPartialAt = nil
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.listening else { self.endSilenceWatch(); return }
            let now = Date()
            let quiet = self.lastPartialAt.map { now.timeIntervalSince($0) > 1.2 }
            let nothingSaid = self.lastPartialAt == nil && now.timeIntervalSince(self.listenStartedAt) > 8
            let tooLong = now.timeIntervalSince(self.listenStartedAt) > 60
            if quiet == true || nothingSaid || tooLong {
                self.endSilenceWatch()
                self.stopListening()
            }
        }
    }

    func endSilenceWatch() {
        silenceTimer?.invalidate()
        silenceTimer = nil
    }

    // MARK: - Companion: microphone, answer, memory

    /// The saved microphone when it is connected; nil = system default.
    var chosenMicrophone: UInt32? {
        guard companion.microphoneUID != nil else { return nil }
        return MicrophoneChoice.resolve(uid: companion.microphoneUID, in: microphones.inputDevices())?.id
    }

    func showAnswer(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, forcedMode == nil else { return }  // the first-run dry run shows its own result
        answer = t
        answerNote = nil
    }

    func copyAnswer() {
        guard let answer else { return }
        answerNote = AnswerActions.copy(answer, to: pasteboard) ? "Copied" : "Could not copy"
    }

    /// Type the answer into the focused field of the app the user was in.
    /// The brain runs it as a `type` command through the safety gate, in the
    /// current mode (Dry run only shows it). The popover closes first so
    /// focus goes back to that app.
    func insertAnswer(after delay: TimeInterval = 0.35) {
        guard let answer else { return }
        guard let session, status == .connected else {
            answerNote = "Not connected to the brain."
            return
        }
        NSApp.deactivate()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.session === session else { return }
            self.insertPending = session.insertAnswer(answer)
            self.answerNote = self.insertPending ? "Inserting" : "Nothing to insert"
        }
    }

    /// An Insert waits for its `type` command or for the brain's error.
    var insertPending = false

    func insertFinished(ok: Bool, dryRun: Bool) {
        guard insertPending else { return }
        insertPending = false
        answerNote = !ok ? "Insert did not run" : dryRun ? "Dry run: planned, nothing typed" : "Inserted"
    }

    /// Task ids of this session already in memory (ids restart per brain session).
    var rememberedTaskIDs = Set<String>()

    func remember(task: String) {
        memory.record(task: task)
        sendMemory()
    }

    /// The planner context for the brain: the memory when on, else "".
    var memoryContext: String { companion.memoryEnabled ? memory.context() : "" }

    func sendMemory() {
        guard status == .connected else { return }
        session?.setMemory(memoryContext)
    }

    func clearMemory() {
        try? memory.clear()
        sendMemory()
        objectWillChange.send()
    }

    // MARK: - Task bookkeeping

    func taskUpdated(_ t: TaskUpdated) {
        TaskBook.update(t, session: brainSession, mode: effectiveMode.rawValue, in: &tasks)
        // Task ids restart with each brain session; this set is cleared on connect.
        if MemoryPolicy.remembers(t, memoryOn: companion.memoryEnabled, firstRun: forcedMode != nil),
           rememberedTaskIDs.insert(t.task_id).inserted {
            remember(task: t.title)
        }
        HistoryStore.save(tasks)
        demoProgress(t)
    }

    func commandDone(_ c: WireCommand, _ out: ExecOutcome) {
        let delivered = out.ok && out.via != "none"
        var s = Step(id: c.cmd_id, line: c.line, text: Step.words(for: c.line, ok: delivered, via: out.via),
                     status: out.ok ? .done : .failed, ok: out.ok, via: out.via)
        if let w = confirmStarted.removeValue(forKey: c.cmd_id) { s.waitedMs = Date().timeIntervalSince(w) * 1000 }
        TaskBook.record(s, session: brainSession, in: &tasks)
    }

    func clock(_ c: ClockReport) {
        guard TaskBook.applyClock(c, session: brainSession, in: &tasks) else { return }
        HistoryStore.save(tasks)
    }
}

extension Step {
    /// Plain words for a command line ("click 712 116" -> "Clicked").
    /// Failed or undelivered clicks (`!ok` or `via == "none"`) never read "Clicked".
    static func words(for line: String, ok: Bool = true, via: String = "") -> String {
        guard let c = CommandParser.parse(line)?.command else { return line }
        let undelivered = !ok || via == "none"
        switch c {
        case .type(let t): return undelivered ? "Type failed" : "Typed \"\(t)\""
        case .click: return undelivered ? "Click failed" : "Clicked"
        case .double: return undelivered ? "Double-click failed" : "Double-clicked"
        case .press(let k): return "Pressed \(k.joined(separator: "+"))"
        case .scroll: return "Scrolled"
        case .drag: return "Dragged"
        case .move: return "Moved"
        case .wait(let ms): return "Waited \(ms) ms"
        case .say(let t): return "Said \"\(t)\""
        case .done(let t): return t.isEmpty ? "Done" : t
        case .inspect: return "Looked closer"
        case .pressElement: return undelivered ? "Press failed" : "Pressed"
        case .typeElement(_, let t): return undelivered ? "Type failed" : "Typed \"\(t)\""
        case .focusElement: return "Focused"
        case .open(let name): return "Opened \(name)"
        case .pointAt(_, _, let l), .pointElement(_, let l): return l.isEmpty ? "Pointed" : "Pointed at \"\(l)\""
        case .draw(let d): return DrawWords.done(d)
        case .clearInk: return "Cleared the drawings"
        default: return line
        }
    }
}

enum HistoryStore {
    /// Off for `--self-test`: its dry run never reads or joins the user's history.
    static var enabled = true
    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Swoopdrop")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }
    static func load() -> [TaskRecord] {
        guard enabled, let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([TaskRecord].self, from: d)) ?? []
    }
    static func save(_ t: [TaskRecord]) {
        guard enabled else { return }
        if let d = try? JSONEncoder().encode(Array(t.prefix(200))) { try? d.write(to: url, options: .atomic) }
    }
}

/// Permission checks; none of these prompt.
final class PermissionsModel: ObservableObject {
    @Published var screen = CGPreflightScreenCaptureAccess()
    @Published var accessibility = AXIsProcessTrusted()
    // Microphone state lives in MicrophonePermission (SwoopdropClient/Audio.swift).
    var readScreen: () -> Bool = { CGPreflightScreenCaptureAccess() }
    var readAccessibility: () -> Bool = { AXIsProcessTrusted() }
    var isWindowActive: (() -> Bool)?
    private(set) weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    var isPolling: Bool { timer != nil }

    private var canPoll: Bool {
        if let check = isWindowActive { return check() }
        guard let w = window else { return false }
        return w.isVisible && w.isKeyWindow
    }

    func attach(to window: NSWindow?) {
        if self.window === window {
            syncPolling()
            return
        }
        detach()
        guard let window else { return }
        self.window = window
        let nc = NotificationCenter.default
        observers = [
            nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.refresh()
                self?.poll()
            },
            nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.stopPolling()
            },
            nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                self?.stopPolling()
            },
        ]
        refresh()
        syncPolling()
    }

    func detach() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        window = nil
        stopPolling()
    }

    func syncPolling() {
        if canPoll { poll() } else { stopPolling() }
    }

    func poll() {
        guard canPoll else { stopPolling(); return }
        stopPolling()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.pollTick() }
    }

    private func pollTick() {
        guard canPoll else { stopPolling(); return }
        refresh()
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let nextScreen = readScreen()
        if nextScreen != screen { screen = nextScreen }
        let nextAccessibility = readAccessibility()
        if nextAccessibility != accessibility { accessibility = nextAccessibility }
    }
    static func open(_ pane: String) {
        // macOS lists an app under a privacy setting only after the app has asked for it.
        switch pane {
        case "Privacy_Microphone":
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                return
            }
        case "Privacy_SpeechRecognition":
            let current = SFSpeechRecognizer.authorizationStatus()
            SpeechRecognitionPermission.logStatus(context: "PermissionsModel.open", status: current)
            if current == .notDetermined {
                DispatchQueue.main.async {
                    NSApp.activate(ignoringOtherApps: true)
                    SFSpeechRecognizer.requestAuthorization { st in
                        SpeechRecognitionPermission.logStatus(context: "PermissionsModel.open-callback", status: st)
                    }
                }
                return
            }
            guard current == .denied || current == .restricted else { return }
        case "Privacy_ScreenCapture":
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        case "Privacy_Accessibility":
            if !AXIsProcessTrusted() {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
        default: break
        }
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(u) }
    }
}
