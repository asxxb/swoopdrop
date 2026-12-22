import Speech
import SwoopdropClient
import SwoopdropCore
import SwiftUI

/// Settings: 700 x 520, sidebar + grouped forms.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General", voice = "Voice", models = "Models", safety = "Safety", shortcuts = "Shortcuts", privacy = "Privacy", about = "About"
        var id: String { rawValue }
        var icon: (String, Color) {
            switch self {
            case .general: return ("gearshape.fill", P.ink2)
            case .voice: return ("mic.fill", P.canopy)
            case .models: return ("cpu", P.sky)
            case .safety: return ("shield.fill", P.ink2)
            case .shortcuts: return ("command", P.ink3)
            case .privacy: return ("lock.fill", P.canopy)
            case .about: return ("info", P.ink3)
            }
        }
    }

    @ObservedObject var state: AppState
    @State var pane: Pane? = .general
    @StateObject var mic = MicrophonePermission()
    @ObservedObject var speech: SpeechRecognitionPermission
    @StateObject var perms = PermissionsModel()
    @State var settingsWindow: NSWindow?
    @State var privacyVisible = false
    @State var runLogsDeleted: Int?

    init(state: AppState) {
        self.state = state
        _speech = ObservedObject(wrappedValue: state.speechPermission)
    }

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { p in
                Label {
                    Text(p.rawValue).font(T.body)
                } icon: {
                    Image(systemName: p.icon.0).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(RoundedRectangle(cornerRadius: 5).fill(p.icon.1.opacity(0.85)))
                }
                .tag(p)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            Group {
                switch pane ?? .general {
                case .general: general
                case .models: models
                case .safety: safety
                case .privacy: privacy
                case .shortcuts: shortcuts
                case .voice: voice
                case .about: about
                }
            }
            .formStyle(.grouped)
            .toggleStyle(CanopySwitch())
            .safeAreaInset(edge: .top, spacing: 0) {
                Text((pane ?? .general).rawValue).font(T.title).foregroundStyle(P.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.top, 14)
            }
        }
        .tint(P.canopy)
        .frame(width: 700, height: 520)
        .background(WindowObserver { settingsWindow = $0 })
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { n in
            if (n.object as? NSWindow) === settingsWindow { privacyVisible = false }
        }
    }

    var general: some View {
        Form {
            Section(header: FormHeader("Behaviour")) {
                LabeledContent("Input mode") {
                    ModeSegments(mode: $state.mode, driveAllowed: state.driveConsent).frame(width: 320)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Speed")
                        Spacer()
                        Text("Careful").font(T.caption).foregroundStyle(P.ink3)
                        Slider(value: $state.speed, in: 0...1, step: 0.5).frame(width: 150)
                        Text("Fast").font(T.caption).foregroundStyle(P.ink3)
                    }
                    Text("Careful waits for the screen to settle after every step.").font(T.callout).foregroundStyle(P.ink2)
                }
                Toggle("Show the buddy", isOn: $state.showBuddy)
                Toggle("Follow my cursor when idle", isOn: $state.followCursor)
            }
            Section(header: FormHeader("Drawing on screen")) {
                Toggle(isOn: $state.drawingOn) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Let Swoopdrop draw on my screen")
                        Text("Boxes, arrows, numbered steps, notes and written answers. Esc clears them; click one to dismiss it.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                Toggle(isOn: $state.drawingsVisible) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Let the model see its drawings")
                        Text("On: the drawings are in the screenshots, so the model can check where it drew. Private mode never includes them.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                Picker("Pointer speed", selection: $state.cursorSpeed) {
                    Text("Slow").tag(Theme.Buddy.Speed.slow)
                    Text("Normal").tag(Theme.Buddy.Speed.normal)
                    Text("Fast").tag(Theme.Buddy.Speed.fast)
                }
                .pickerStyle(.segmented)
            }
            startupSection
            brainSection
            Section(header: FormHeader("Setup")) {
                LabeledContent("Onboarding") {
                    Button("Run onboarding again") { state.runOnboarding() }
                        .accessibilityHint("Opens the first-run setup from the start. Your settings and consent stay.")
                }
            }
        }
    }

    var safetySection: some View {
        Section(header: FormHeader("Safety")) {
            Toggle(isOn: $state.confirmRisky) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ask before sending, deleting, paying or entering a password")
                    Text("Everything else runs without asking. Off: Swoopdrop never asks.").font(T.callout).foregroundStyle(P.ink2)
                }
            }
            Stepper(value: $state.countdown, in: 1...10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack { Text("Countdown"); Spacer(); Text("\(state.countdown) s").font(T.mono.monospacedDigit()).foregroundStyle(P.ink2) }
                    Text("How long a confirmation waits. If you don't choose Now, Swoopdrop does not do it.").font(T.callout).foregroundStyle(P.ink2)
                }
            }
            Toggle(isOn: $state.driveConsent) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow Drive mode")
                    Text("Drive uses your real mouse and keyboard. Press Esc twice to stop.").font(T.callout).foregroundStyle(P.ink2)
                }
            }
            LabeledContent("Stop") { Text("Esc twice, always on").foregroundStyle(P.ink2) }
            VStack(alignment: .leading, spacing: 4) {
                Picker("Pointer tolerance", selection: $state.pointerTolerance) {
                    ForEach(PointerTolerance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(state.pointerTolerance.note + " Used in Drive and Dry-run.").font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }

    var brainSection: some View {
        Section(header: FormHeader("Brain")) {
            LabeledContent("Brain") {
                HStack(spacing: 8) {
                    statusDot
                    TextField("", text: $state.brainURL).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 230)
                    if case .unreachable = state.status { Button("Retry") { state.connect() } }
                }
            }
            if let note = state.brainNote {
                Text(note).font(T.callout).foregroundStyle(P.ink2).textSelection(.enabled)
            }
            Toggle(isOn: $state.autoStartBrain) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Start the brain automatically")
                    Text("When nothing answers at a local brain URL, Swoopdrop starts one with your model and key.")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
        }
    }

    var statusDot: some View {
        let (text, color): (String, Color) = {
            switch state.status {
            case .connected: return ("Connected", P.landed)
            case .connecting: return ("Connecting", P.hold)
            case .unreachable: return ("Not reachable", P.cutaway)
            case .off: return ("Not connected", P.ink3)
            }
        }()
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(T.caption).foregroundStyle(P.ink2)
        }
    }

    @State var keyDraft = KeychainDraft()
    @State private var agyCode = ""

    private var modelChoices: [String] {
        var list = state.availableModels
        let current = state.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty && !list.contains(current) { list.append(current) }
        if !list.contains(BrainLaunch.fallbackModel) { list.append(BrainLaunch.fallbackModel) }
        return list
    }

    var models: some View {
        Form {
            brainSection
            agySection
            Section(header: FormHeader("Model endpoint")) {
                LabeledContent("Base URL") {
                    TextField(BrainLaunch.defaultBaseURL, text: $state.baseURL)
                        .font(T.mono).textFieldStyle(.roundedBorder).frame(width: 240)
                        .onSubmit {
                            state.fetchModels()
                            state.brainSettingsChanged()
                        }
                }
                if KeychainStore.has(account: BrainLaunch.apiKeyAccount) && !keyDraft.replacing {
                    LabeledContent("API key") {
                        HStack(spacing: 8) {
                            Text("Saved in Keychain").font(T.callout).foregroundStyle(P.ink2)
                            Button("Replace") { keyDraft.beginReplacement() }
                        }
                    }
                } else {
                    LabeledContent("API key") {
                        HStack {
                            SecureField("Optional for local endpoints", text: $keyDraft.value)
                                .textFieldStyle(.roundedBorder).frame(width: 190)
                            Button("Save") {
                                if keyDraft.save(using: { KeychainStore.save($0, account: BrainLaunch.apiKeyAccount) }) {
                                    state.keySaved()
                                }
                            }.disabled(!keyDraft.canSave)
                        }
                    }
                }
                if keyDraft.saveFailed { Text("Could not save to Keychain. Try again.").foregroundStyle(.red) }
                LabeledContent("Model") {
                    HStack(spacing: 6) {
                        if !state.availableModels.isEmpty {
                            Picker("", selection: Binding(get: {
                                state.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? BrainLaunch.fallbackModel : state.model
                            }, set: { value in
                                state.model = value
                                state.demoMode = false
                                state.brainSettingsChanged()
                            })) {
                                ForEach(modelChoices, id: \.self) { Text($0).font(T.mono).tag($0) }
                            }.labelsHidden().frame(width: 175)
                        } else {
                            TextField(BrainLaunch.fallbackModel, text: $state.model)
                                .font(T.mono).textFieldStyle(.roundedBorder).frame(width: 175)
                                .onSubmit {
                                    state.demoMode = false
                                    state.brainSettingsChanged()
                                }
                        }
                        Button(state.fetchingModels ? "…" : "Refresh") { state.fetchModels() }
                            .disabled(state.fetchingModels)
                    }
                }
                if !state.availableModels.isEmpty {
                    LabeledContent("Custom model") {
                        TextField(BrainLaunch.fallbackModel, text: $state.model)
                            .font(T.mono).textFieldStyle(.roundedBorder).frame(width: 240)
                            .onSubmit {
                                state.demoMode = false
                                state.brainSettingsChanged()
                            }
                    }
                }
                if let status = state.modelsStatus {
                    Text(status).font(T.callout).foregroundStyle(P.ink2)
                }
                if state.demoMode {
                    LabeledContent("Demo mode") {
                        Button("Use configured model") { state.useConfiguredModel() }
                    }
                }
                Text("The API key in your login Keychain (\(BrainLaunch.apiKeyAccount)) is used for the planner and handed only to the brain Swoopdrop starts on this Mac. Model choices load from <base URL>/models with fallback '\(BrainLaunch.fallbackModel)'.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
        }
        .onAppear {
            state.fetchModels()
            if state.agyStatus == .unknown { state.refreshAgy() }
        }
    }

    private var agyStatusIsError: Bool {
        if case .failed = state.agyStatus { return true }
        return false
    }

    private var agyStatusText: String {
        switch state.agyStatus {
        case .unknown, .checking: return "Checking…"
        case .notInstalled: return "Not installed"
        case .installing: return "Installing…"
        case .needsLogin: return "Signed out (login required)"
        case .signingIn: return "Opening Google sign-in…"
        case .awaitingCode: return "Waiting for sign-in code"
        case .verifying: return "Verifying…"
        case .loggingOut: return "Signing out…"
        case .deleting: return "Deleting…"
        case .ready: return state.useAgy ? "In use" : "Signed in"
        case .failed(let msg): return msg
        }
    }

    var agySection: some View {
        Section(header: FormHeader("Antigravity CLI")) {
            LabeledContent("Status") {
                HStack(spacing: 6) {
                    if state.agyStatus == .ready && state.useAgy {
                        Circle().fill(P.landed).frame(width: 6, height: 6)
                    }
                    Text(agyStatusText)
                        .font(T.callout)
                        .foregroundStyle(agyStatusIsError ? P.cutaway : P.ink2)
                }
            }
            if state.agyStatus == .awaitingCode {
                LabeledContent("Sign-in code") {
                    HStack(spacing: 6) {
                        SecureField("Paste code from browser (60 s)", text: $agyCode)
                            .textFieldStyle(.roundedBorder).frame(width: 190)
                            .onSubmit { state.submitAgyCode(agyCode); agyCode = "" }
                        Button("Continue") { state.submitAgyCode(agyCode); agyCode = "" }
                            .disabled(agyCode.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            LabeledContent("Actions") {
                HStack(spacing: 8) {
                    switch state.agyStatus {
                    case .unknown, .checking, .installing, .signingIn, .verifying, .loggingOut, .deleting:
                        ProgressView().controlSize(.small)
                        Button("Refresh") { state.refreshAgy() }.disabled(true)
                    case .notInstalled:
                        Button("Install AGY CLI") { state.installAgy() }
                    case .needsLogin, .awaitingCode:
                        Button("Sign in with Google") { state.beginAgyLogin() }
                        Button("Delete AGY CLI", role: .destructive) { state.deleteAgy() }
                    case .ready:
                        if state.useAgy {
                            Button("Use endpoint instead") { state.useConfiguredModel() }
                        } else {
                            Button("Use AGY CLI") { state.useAgyModel() }
                        }
                        Button("Log out") { state.logoutAgy() }
                        Button("Delete AGY CLI", role: .destructive) { state.deleteAgy() }
                    case .failed:
                        Button("Retry") { state.refreshAgy() }
                        if AgyCLI.find() != nil {
                            Button("Delete AGY CLI", role: .destructive) { state.deleteAgy() }
                        }
                    }
                }
            }
            Text("Free Google sign-in via the agy command. Screenshots go to Google when AGY CLI is in use.")
                .font(T.callout).foregroundStyle(P.ink2)
        }
    }

    var safety: some View { Form { safetySection } }

    var privacy: some View {
        Form {
            Section(header: FormHeader("What leaves your Mac")) {
                Picker("Share", selection: $state.captureMode) {
                    Text("Whole screen").tag(CaptureMode.screen)
                    Text("Private mode: one app").tag(CaptureMode.app)
                }
                if state.captureMode == .app {
                    Picker("App to share", selection: $state.privateApp) {
                        Text("Pick an app").tag("")
                        ForEach(Self.appChoices(state.privateApp), id: \.self) { Text($0).tag($0) }
                    }
                }
                Text(state.sendingText + ".").font(T.callout).foregroundStyle(P.ink2)
                Text(state.captureMode == .screen
                     ? "Every window on the display you are using streams to the model while Swoopdrop runs, plus your voice and the text of the app you are using."
                     : "Only that app's windows are sent; everything else is blacked out, and Swoopdrop reads and acts in that app only.")
                    .font(T.callout).foregroundStyle(P.ink2)
                if state.companion.memoryEnabled {
                    Text(state.shownRecipients.isEmpty ? Disclosure.memoryLocal : Disclosure.memorySent)
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
            Section(header: FormHeader("What the model sees")) {
                Toggle("Let the model see Swoopdrop", isOn: $state.letModelSeeSwoopdrop)
                Text("Off: the buddy, pills and popover are hidden from screen capture.").font(T.callout).foregroundStyle(P.ink2)
            }
            Section(header: FormHeader("Debugging")) {
                Toggle("Keep run logs for debugging", isOn: $state.keepRunLogs)
                Text("Saves what the brain does each turn (your request, the commands it ran and timings) in a file on this Mac. Nothing is sent anywhere. Only the newest 30 files are kept. Applies the next time the brain starts.")
                    .font(T.callout).foregroundStyle(P.ink2)
                HStack(spacing: 10) {
                    Button("Delete all run logs") { runLogsDeleted = state.deleteRunLogs() }
                    if let n = runLogsDeleted {
                        Text(n == 0 ? "Nothing to delete." : "Deleted \(n) file\(n == 1 ? "" : "s").")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
            }
            memorySection
            Section(header: FormHeader("Permissions")) {
                permissionRow("Screen Recording", perms.screen) {
                    PermissionsModel.open("Privacy_ScreenCapture")
                }
                permissionRow("Accessibility", perms.accessibility) {
                    PermissionsModel.open("Privacy_Accessibility")
                }
                permissionRow("Microphone", mic.status == .authorized,
                              button: mic.status == .notDetermined ? "Allow" : "Open") {
                    Task { await mic.resolve { PermissionsModel.open("Privacy_Microphone") } }
                }
                .disabled(mic.requesting)
                permissionRow("Speech Recognition", speech.status == .authorized,
                              button: Self.speechButtonTitle(for: speech.status)) {
                    Task { await speech.resolve { PermissionsModel.open("Privacy_SpeechRecognition") } }
                }
                .disabled(speech.requesting)
                if let guidance = Self.speechSettingsGuidance(for: speech.status) {
                    Text(guidance)
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
            .onAppear {
                privacyVisible = true
                perms.refresh()
                mic.refresh()
                speech.refresh()
            }
            .onDisappear { privacyVisible = false }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                guard privacyVisible, settingsWindow?.isVisible != false else { return }
                perms.refresh()
                mic.refresh()
                speech.refresh()
            }
        }
    }

    /// Running apps for the Private mode picker, keeping the saved one listed.
    static func appChoices(_ saved: String) -> [String] {
        var apps = AppState.shareableApps()
        if !saved.isEmpty, !apps.contains(saved) { apps.insert(saved, at: 0) }
        return apps
    }

    func permissionRow(_ name: String, _ ok: Bool, button: String? = "Open", action: @escaping () -> Void) -> some View {
        LabeledContent(name) {
            HStack {
                Image(systemName: ok ? "checkmark.circle.fill" : "circle").foregroundStyle(ok ? P.landed : P.ink3)
                if let button {
                    Button(button, action: action)
                }
            }
        }
    }

    static func speechButtonTitle(for status: SFSpeechRecognizerAuthorizationStatus) -> String? {
        switch status {
        case .notDetermined: return "Allow"
        case .denied, .restricted: return "Open Settings"
        case .authorized: return nil
        @unknown default: return nil
        }
    }

    static func speechSettingsGuidance(for status: SFSpeechRecognizerAuthorizationStatus) -> String? {
        switch status {
        case .denied:
            return "Speech Recognition was denied. Turn on Swoopdrop in System Settings > Privacy & Security > Speech Recognition."
        case .restricted:
            return "Speech Recognition is restricted on this Mac. Check System Settings > Privacy & Security > Speech Recognition."
        case .notDetermined, .authorized:
            return nil
        @unknown default:
            return nil
        }
    }

    var shortcuts: some View {
        Form {
            Section(header: FormHeader("Keys")) {
                Toggle(isOn: $state.holdToTalk) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hold to talk")
                        Text("Hold the keys below and speak; release to send. Off by default: the double-tap gesture below is the main way to talk.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                LabeledContent("Push to talk (hold)") {
                    ShortcutRecorder(current: state.companion.talk, others: [state.companion.stop, state.companion.open],
                                     clearable: false) { s in
                        if let s { state.companion.talk = s }
                    }
                    .disabled(!state.holdToTalk)
                }
                LabeledContent("Open the command box") {
                    ShortcutRecorder(current: state.companion.open, others: [state.companion.talk, state.companion.stop],
                                     clearable: true) { s in
                        state.companion.open = s
                    }
                }
                if let note = state.openShortcutNote { Text(note).font(T.callout).foregroundStyle(P.cutaway) }
                LabeledContent("Stop everything") { Keycap(text: "Esc Esc") }
                LabeledContent("Also stop with") {
                    ShortcutRecorder(current: state.companion.stop, others: [state.companion.talk, state.companion.open],
                                     clearable: true) { s in
                        state.companion.stop = s
                    }
                }
                LabeledContent("Confirm / cancel") { HStack { Keycap(text: "Return"); Keycap(text: "Esc") } }
                if let note = state.shortcutNote { Text(note).font(T.callout).foregroundStyle(P.cutaway) }
                Text("Esc twice always stops everything and cannot be changed. Shortcuts macOS already uses (Spotlight, screenshots, app switching and others) are refused.")
                    .font(T.callout).foregroundStyle(P.ink2)
                if state.companion.talk != .defaultTalk {
                    Button("Restore ⌃Space") { state.companion.talk = .defaultTalk }.buttonStyle(LinkButton())
                }
            }
            Section(header: FormHeader("Wake gesture")) {
                Picker("Double-tap to talk", selection: $state.wakeGesture) {
                    ForEach(WakeGesture.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if let note = state.wakeGestureNote {
                    Text(note).font(T.callout).foregroundStyle(P.cutaway)
                }
                Text("Double-tap, say what you want, then stop talking: Swoopdrop listens until you pause. The microphone opens only after the double-tap. Needs Accessibility or Input Monitoring so macOS lets Swoopdrop see the key presses. It only watches for the double-tap and never records typing.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            Section(header: FormHeader("Wake word")) {
                Toggle(isOn: $state.wakeWord) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Say “Swoopdrop” or “Soup” to talk")
                        Text("Off by default. “Soup” is only heard at the start of what you say.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                if let note = state.wakeWordNote {
                    Text(note).font(T.callout).foregroundStyle(P.cutaway)
                }
                Text("While this is on, the microphone is always open and macOS shows its orange microphone indicator. Speech is recognised on your Mac only. What is heard while waiting is checked for the phrase and thrown away: nothing is saved or sent. After the phrase, wait until the cursor shows it is listening, then say what you want. Uses more battery.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }

    @State var microphoneList: [AudioInputDevice] = []

    var voice: some View {
        Form {
            Section(header: FormHeader("Voice")) {
                Picker("Microphone", selection: Binding(get: { state.companion.microphoneUID ?? "" },
                                                        set: { state.companion.microphoneUID = $0.isEmpty ? nil : $0 })) {
                    Text("System default").tag("")
                    ForEach(microphoneList) { Text($0.name).tag($0.uid) }
                    if let uid = state.companion.microphoneUID, MicrophoneChoice.resolve(uid: uid, in: microphoneList) == nil {
                        Text("Not connected (system default)").tag(uid)
                    }
                }
                Text("The microphone opens only while you hold the talk keys, and stops when you release them. A chosen microphone that is unplugged falls back to the system default.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            Section(header: FormHeader("Speech to text")) {
                LabeledContent("Engine") {
                    Text("Apple Speech (on-device)").font(T.body)
                }
                Text("Speech is transcribed on this Mac with requiresOnDeviceRecognition. No audio is sent to the brain or any cloud server; only the transcribed text of your request goes to the model you picked.")
                    .font(T.callout).foregroundStyle(P.ink2)
                Picker("Language", selection: Binding(get: { state.voiceLanguage }, set: { code in
                    state.voiceLanguage = code
                    state.brainSettingsChanged()
                })) {
                    ForEach(BrainLaunch.Voice.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                Text("The language you speak. Used by on-device speech recognition and named in the model prompt.")
                    .font(T.callout).foregroundStyle(P.ink2)
                if !OnDeviceSpeechRecognizer.isOnDeviceSupported(language: state.voiceLanguage) {
                    Text(OnDeviceSpeechError.onDeviceUnsupported(OnDeviceSpeechRecognizer.languageLabel(for: state.voiceLanguage)).localizedDescription)
                        .font(T.callout).foregroundStyle(P.ink)
                }
            }
            Section(header: FormHeader("Spoken replies")) {
                Toggle(isOn: $state.voiceOn) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Speak replies")
                        Text("Off by default. Answers are always written on screen; this reads them out loud too.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                Picker("Voice", selection: $state.voiceName) {
                    Text("Default").tag("")
                    ForEach(SystemSpeech.voices, id: \.id) { v in Text(v.name).tag(v.id) }
                }
                .disabled(!state.voiceOn)
                HStack {
                    Text("Rate")
                    Spacer()
                    Text("Slow").font(T.caption).foregroundStyle(P.ink3)
                    Slider(value: $state.voiceRate, in: 0...1).frame(width: 150)
                    Text("Fast").font(T.caption).foregroundStyle(P.ink3)
                }
                .disabled(!state.voiceOn)
                LabeledContent("Test") {
                    Button("Play a test reply") { state.playTestReply() }
                        .accessibilityHint("Speaks one sample line in the chosen voice. No microphone needed.")
                }
                .disabled(!state.voiceOn)
                Text("Spoken on this Mac: no key, nothing leaves your computer. The talk keys or Esc stop it at once.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
        }
        .onAppear { microphoneList = state.microphones.inputDevices() }
    }

    @State var launchAtLogin = false
    @State var launchNote: String?

    var startupSection: some View {
        Section(header: FormHeader("Startup")) {
            Toggle("Open Swoopdrop at login", isOn: Binding(get: { launchAtLogin }, set: { on in
                state.loginItem.set(on)
                launchAtLogin = state.loginItem.isOn
                launchNote = state.loginItem.note
            }))
            if let launchNote { Text(launchNote).font(T.callout).foregroundStyle(P.ink2) }
        }
        .onAppear {
            launchAtLogin = state.loginItem.isOn
            launchNote = state.loginItem.note
        }
    }

    @State var memoryContents = MemoryStore.Contents()

    var memorySection: some View {
        Section(header: FormHeader("Memory")) {
            Toggle(isOn: $state.companion.memoryEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Remember my recent tasks and preferences")
                    Text("Kept only on this Mac in ~/.swoopdrop/memory.json (readable by you alone). A short summary goes to the model you picked with each request, so it plans with your context. Nothing else leaves the Mac.")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
            if memoryContents.isEmpty {
                Text("Nothing remembered yet.").font(T.callout).foregroundStyle(P.ink3)
            } else {
                ForEach(memoryContents.preferences) { e in
                    LabeledContent("Preference") { Text(e.text).font(T.callout).lineLimit(2).textSelection(.enabled) }
                }
                ForEach(memoryContents.tasks) { e in
                    LabeledContent("Task") { Text(e.text).font(T.callout).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
                }
            }
            Button("Clear memory") {
                state.clearMemory()
                memoryContents = state.memory.load()
            }
            .disabled(memoryContents.isEmpty)
        }
        .onAppear { memoryContents = state.memory.load() }
    }

    var about: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    DropMark(size: 36)
                    VStack(alignment: .leading) {
                        Text("Swoopdrop").font(T.title)
                        Text("Version \(Swoopdrop.version). Open source, model-agnostic.").font(T.callout).foregroundStyle(P.ink2)
                    }
                }
            }
        }
    }
}
