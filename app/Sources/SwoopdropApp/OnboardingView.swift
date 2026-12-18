import AppKit
import SwoopdropClient
import SwoopdropCore
import SwiftUI

/// First run: seven screens, one idea each (SwoopdropCore `OnboardingFlow`
/// holds the order and the gates). 720 x 660, hidden title bar.
///
/// Gates kept from before: nothing is captured or sent before the disclosure
/// is accepted for everyone who would receive data (`AppState.connect()`
/// still refuses on its own), Skip never passes the disclosure or the
/// permissions page, and the only step that can send (a dry run on your own
/// screen) needs the consent at that moment.
struct OnboardingView: View {
    @ObservedObject var state: AppState
    @StateObject var perms = PermissionsModel()
    @StateObject var mic = MicrophonePermission()
    @ObservedObject var speech: SpeechRecognitionPermission
    @State var flow: OnboardingFlow
    @State var keyDraft = KeychainDraft()
    @State private var agyCode = ""
    @State private var showAgyHelp = false
    @State private var openProvider: String?
    @State private var opencodeFound = OpencodeCLI.find() != nil
    @State var apps: [String] = []
    @State var guide: GuidePhase
    @State var guideTask: Task<Void, Never>?
    @State var launchAtLogin = false
    @State var launchNote: String?
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.colorScheme) var scheme
    @Environment(\.onboardingStatic) var isStatic
    @ScaledMetric(relativeTo: .largeTitle) var titleSize: CGFloat = 32
    @ScaledMetric(relativeTo: .title3) var subtitleSize: CGFloat = 16
    /// Screenshots only: Accessibility, Screen Recording, Microphone, Speech Recognition as shown.
    var previewGrants: [Bool]?
    var finish: () -> Void

    static let size = CGSize(width: 720, height: 700)
    static let heroHeight: CGFloat = 168

    init(state: AppState, flow: OnboardingFlow = OnboardingFlow(), guide: GuidePhase = .idle,
         previewGrants: [Bool]? = nil, openProvider: String? = "agy", finish: @escaping () -> Void = {}) {
        self.state = state
        _speech = ObservedObject(wrappedValue: state.speechPermission)
        _flow = State(initialValue: flow)
        _guide = State(initialValue: guide)
        _openProvider = State(initialValue: openProvider)
        self.previewGrants = previewGrants
        self.finish = finish
    }

    var facts: OnboardingFlow.Facts { OnboardingFlow.Facts(consentCovered: state.disclosureAccepted) }

    var body: some View {
        ZStack {
            OB.surface
            Group {
                if flow.step == .welcome { welcome } else { stepPage }
            }
            .id(flow.step)
            .transition(pageTransition)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .ignoresSafeArea()
        .background(WindowObserver { window in perms.attach(to: window) })
        .onAppear {
            perms.poll()
            mic.refresh()
            speech.refresh()
            apps = SettingsView.appChoices(state.privateApp)
            launchAtLogin = state.loginItem.isOn
            launchNote = state.loginItem.note
        }
        .onDisappear {
            perms.detach()
            guideTask?.cancel()
            state.testVoice?.stop()
        }
        // Back from System Settings: pick up a switch turned on there.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard perms.window?.isVisible == true else { return }
            mic.refresh()
            speech.refresh()
            perms.refresh()
        }
    }

    var pageTransition: AnyTransition {
        reduceMotion ? .opacity
            : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                          removal: .move(edge: .leading).combined(with: .opacity))
    }

    var pageAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.5, dampingFraction: 0.88)
    }

    // MARK: - Moves

    func move(_ change: (inout OnboardingFlow) -> Bool) {
        var f = flow
        guard change(&f) else { return }
        if f.finished { complete(); return }
        withAnimation(pageAnimation) { flow = f }
    }

    func primary() {
        switch flow.step {
        case .share:
            state.acceptDisclosure()
            move { $0.next(facts) }
        default:
            move { $0.next(facts) }
        }
    }

    func complete() {
        guideTask?.cancel()
        state.testVoice?.stop()
        state.onboarded = true
        finish()
    }

    var primaryTitle: String {
        switch flow.step {
        case .welcome: return "Get started"
        case .share: return "I understand"
        case .firstTry: return "Done"
        default: return "Continue"
        }
    }

    var primaryEnabled: Bool {
        switch flow.step {
        case .share: return !(state.captureMode == .app && state.sharedApp == nil)
        case .firstTry: return flow.canFinish(facts)
        default: return true
        }
    }

    var primaryHint: String {
        switch flow.step {
        case .share: return "Agrees to what is sent and to whom, then goes to Permissions. Nothing is sent before this."
        case .firstTry: return "Finishes setup. You can change all of this in Settings."
        default: return "Goes to \(OnboardingStep(rawValue: flow.step.rawValue + 1)?.name ?? "the next step")"
        }
    }

    // MARK: - Layout

    var welcome: some View {
        ZStack {
            OB.sky(scheme)
            WelcomeArt(reduceMotion: reduceMotion || isStatic).accessibilityHidden(true)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Text("Swoopdrop")
                    .font(.system(size: titleSize * 1.75, weight: .bold)).tracking(-1.5)
                    .foregroundStyle(OB.heroInk)
                    .obLabel("Swoopdrop")
                    .accessibilityAddTraits(.isHeader)
                Text("Say what you want done.\nSwoopdrop sees your screen and does it.")
                    .font(.system(size: subtitleSize * 1.35, weight: .medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(OB.heroInk)
                    .padding(.top, 10)
                    .fixedSize(horizontal: false, vertical: true)
                Button(primaryTitle) { primary() }
                    .buttonStyle(OBPrimaryButton())
                    .keyboardShortcut(.defaultAction)
                    .obControl(primaryTitle, hint: "Starts setup: six short steps. Return also does this.")
                    .padding(.top, 28)
                Spacer(minLength: 0)
                Text("Six short steps. Change anything later in Settings.")
                    .font(.system(.callout, weight: .medium)).foregroundStyle(OB.heroInk)
                    .padding(.bottom, 26)
            }
            .padding(.horizontal, 48)
            .padding(.top, 150)
        }
    }

    /// The model and permissions pages carry the most; their sky band is shorter.
    var heroHeight: CGFloat { (flow.step == .model || flow.step == .permissions) ? 124 : Self.heroHeight }

    var stepPage: some View {
        VStack(spacing: 0) {
            hero.frame(height: heroHeight).frame(maxWidth: .infinity).clipped().accessibilityHidden(true)
            progress.padding(.horizontal, 40).padding(.top, 16)
            scrolling {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    stepBody.padding(.top, 16)
                }
                .padding(.horizontal, 40)
                .padding(.top, 12)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(OB.line).frame(height: 1).accessibilityHidden(true)
            footer.padding(.horizontal, 40).padding(.vertical, 14)
        }
    }

    /// A ScrollView in the app (large text never clips); plain in the PNG
    /// renderer, which cannot draw AppKit-backed views.
    @ViewBuilder func scrolling<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if isStatic {
            content().frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped()
        } else {
            ScrollView { content() }.frame(maxHeight: .infinity)
        }
    }

    var progress: some View {
        HStack(spacing: 12) {
            HStack(spacing: 5) {
                ForEach(OnboardingStep.allCases.dropFirst(), id: \.self) { s in
                    Capsule()
                        .fill(s <= flow.step ? OB.action : OB.line)
                        .frame(width: s == flow.step ? 28 : 14, height: 5)
                }
            }
            Text("\(flow.step.rawValue) of \(OnboardingFlow.count - 1)  ·  \(flow.step.name)")
                .font(.system(.callout, weight: .semibold)).foregroundStyle(OB.ink2)
            Spacer()
        }
        .accessibilityElement(children: .ignore)
        .obLabel("Step \(flow.step.rawValue) of \(OnboardingFlow.count - 1): \(flow.step.name)")
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(copy.title)
                .font(.system(size: titleSize, weight: .bold)).tracking(-0.6)
                .foregroundStyle(OB.ink)
                .fixedSize(horizontal: false, vertical: true)
                .obLabel(copy.title)
                .accessibilityAddTraits(.isHeader)
            Text(copy.subtitle)
                .font(.system(size: subtitleSize))
                .foregroundStyle(OB.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var footer: some View {
        HStack(spacing: 14) {
            if flow.canGoBack {
                Button { move { $0.back() } } label: {
                    Label("Back", systemImage: "chevron.left").labelStyle(.titleAndIcon)
                }
                .buttonStyle(OBTextButton())
                .keyboardShortcut(.cancelAction)
                .obControl("Back", hint: "Goes to the previous step. Esc also goes back.")
            }
            Spacer()
            if let note = footerNote {
                Text(note).font(.system(.callout, weight: .medium)).foregroundStyle(OB.ink2)
            }
            if flow.canSkip {
                Button("Skip") { move { $0.skip(facts) } }
                    .buttonStyle(OBTextButton())
                    .obControl("Skip", hint: skipHint)
            }
            Button(primaryTitle) { primary() }
                .buttonStyle(OBPrimaryButton())
                .keyboardShortcut(.defaultAction)
                .disabled(!primaryEnabled)
                .obControl(primaryTitle, hint: primaryHint + ". Return also does this.")
        }
    }

    var skipHint: String {
        if let target = flow.skipTarget(facts) { return "Keeps the defaults and goes to \(target.name)" }
        return "Keeps the defaults and finishes setup"
    }

    var footerNote: String? {
        switch flow.step {
        case .permissions: return "\(grantedCount) of 4 allowed"
        case .firstTry where !flow.canFinish(facts): return "Agree to what is sent first"
        default: return nil
        }
    }

    // MARK: - Copy

    struct Copy { let title, subtitle: String }

    var copy: Copy {
        switch flow.step {
        case .welcome: return Copy(title: "Swoopdrop", subtitle: "")
        case .model: return Copy(title: "Pick your model", subtitle: "It plans every step. Each option says who gets your data.")
        case .share: return Copy(title: "What is sent, and to whom", subtitle: "Nothing leaves your Mac until you agree.")
        case .permissions: return Copy(title: "Let Swoopdrop see, hear and act", subtitle: "Each one opens the right page in System Settings.")
        case .voice: return Copy(title: "Talk to it", subtitle: "Answers appear written on screen. Speaking them is up to you.")
        case .modes: return Copy(title: "How it works with you", subtitle: "Background is the default. You can stop it any time.")
        case .firstTry: return Copy(title: "Try it safely", subtitle: "A practice app, right here. Nothing on your Mac is touched.")
        }
    }

    @ViewBuilder var stepBody: some View {
        switch flow.step {
        case .welcome: EmptyView()
        case .model: modelStep
        case .share: shareStep
        case .permissions: permissionsStep
        case .voice: voiceStep
        case .modes: modesStep
        case .firstTry: firstTryStep
        }
    }

    // MARK: - 2. Model

    var hasKey: Bool { state.keyIsSaved(BrainLaunch.apiKeyAccount) }

    /// Who receives data for the configured endpoint, from the same rule as disclosure.
    var dataLine: String {
        let r = state.recipients
        return r.isEmpty ? "Data stays on this Mac" : "Data goes to \(Disclosure.list(r))"
    }

    static let demoLine = "Demo runs on this Mac and never acts. It shows a plan and where it would act. Use your configured model to get work done."

    @ViewBuilder var modelStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(ProviderCatalog.all) { option in
                ProviderRow(option: option,
                            state: providerState(option),
                            recipient: option.id == "endpoint" ? endpointRecipient : nil,
                            expanded: openProvider == option.id,
                            onTap: { openProvider = (openProvider == option.id) ? nil : option.id }) {
                    providerContent(option)
                }
            }
            Text(dataLine).font(.callout).foregroundStyle(OB.ink2).padding(.top, 2)
        }
        .onAppear { if !isStatic { state.refreshAgy() } }
    }

    var endpointRecipient: String? {
        Disclosure.endpointRecipient(baseURL: state.baseURL)
    }

    var selectedProviderID: String {
        state.demoMode ? "demo" : (state.useAgy ? "agy" : (state.useOpencode ? "opencode" : "endpoint"))
    }

    func providerState(_ o: ProviderOption) -> ProviderState {
        switch o.id {
        case "agy": return (state.useAgy && !state.demoMode) ? .inUse : (state.agyStatus == .ready ? .ready : .notSetUp)
        case "opencode": return state.useOpencode ? .inUse : (opencodeFound ? .ready : .notSetUp)
        case "endpoint": return (!state.useAgy && !state.useOpencode && !state.demoMode) ? .inUse : (hasKey ? .ready : .notSetUp)
        case "demo": return state.demoMode ? .inUse : .notSetUp
        default: return .notSetUp
        }
    }

    @ViewBuilder func providerContent(_ o: ProviderOption) -> some View {
        switch o.id {
        case "agy": agySetup
        case "opencode": opencodeSetup
        case "endpoint": endpointSetup
        case "demo": demoSetup
        default: EmptyView()
        }
    }

    @ViewBuilder var opencodeSetup: some View {
        VStack(alignment: .leading, spacing: 10) {
            if opencodeFound {
                if state.useOpencode {
                    Text("OpenCode's free model is your planner.").font(.callout).foregroundStyle(OB.ink2)
                } else {
                    Button("Use OpenCode") { state.useOpencodeModel() }
                        .buttonStyle(OBSecondaryButton())
                        .obControl("Use OpenCode", hint: "Plans with OpenCode's free image-capable model")
                }
            } else {
                Text("OpenCode isn't installed. Install it, then check again:").font(.callout).foregroundStyle(OB.ink2)
                Text("curl -fsSL https://opencode.ai/v2/install | bash")
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                Button("Check again") { opencodeFound = OpencodeCLI.find() != nil }
                    .buttonStyle(OBSecondaryButton())
                    .obControl("Check again", hint: "Checks whether OpenCode is installed now")
            }
            Text("Free models have a daily limit and may use your prompts to improve them. Screenshots are sent to OpenCode's servers.")
                .font(.callout).foregroundStyle(OB.ink2)
        }
    }

    @ViewBuilder var endpointSetup: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Base URL").font(.system(.callout, weight: .semibold)).foregroundStyle(OB.ink2)
                    .frame(width: 72, alignment: .leading)
                Group {
                    if isStatic {
                        OBFieldLook(text: state.baseURL, mono: true)
                    } else {
                        TextField(BrainLaunch.defaultBaseURL, text: $state.baseURL)
                            .font(.system(.body, design: .monospaced))
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                state.demoMode = false
                                state.fetchModels()
                                state.applyBrainSettings()
                            }
                    }
                }
                .obControl("Base URL", hint: "OpenAI-compatible endpoint URL, such as \(BrainLaunch.defaultBaseURL)")
            }
            keyRow
            modelRow
            if state.useAgy || state.useOpencode || state.demoMode {
                Button("Use this endpoint") {
                    state.deactivateAgy(restartBrain: false)
                    state.useOpencode = false
                    state.demoMode = false
                    state.applyBrainSettings()
                }
                .buttonStyle(OBSecondaryButton())
                .obControl("Use this endpoint", hint: "Plans with the endpoint above")
            }
        }
    }

    @ViewBuilder var demoSetup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.demoLine).font(.callout).foregroundStyle(OB.ink2)
                .fixedSize(horizontal: false, vertical: true)
            if !state.demoMode {
                Button("Use the Demo model") {
                    state.useAgy = false
                    state.useOpencode = false
                    state.useDemoModel()
                    state.applyBrainSettings()
                }
                .buttonStyle(OBSecondaryButton())
                .obControl("Use the Demo model", hint: "A scripted model with no key and no network")
            }
        }
    }

    @ViewBuilder var agySetup: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch state.agyStatus {
            case .unknown, .checking:
                agyBusy("Checking…")
            case .notInstalled:
                Button("Install AGY CLI") { state.installAgy() }
                    .buttonStyle(OBSecondaryButton())
                    .obControl("Install AGY CLI", hint: "Runs Google's official installer for the agy command")
            case .installing:
                agyBusy("Installing AGY CLI… about a minute", bar: true)
            case .needsLogin:
                HStack(spacing: 10) {
                    Button("Sign in with Google") { state.beginAgyLogin() }
                        .buttonStyle(OBSecondaryButton())
                        .obControl("Sign in with Google", hint: "Opens Google sign-in in your browser")
                    Button("Delete AGY CLI", role: .destructive) { state.deleteAgy() }
                        .buttonStyle(OBTextButton())
                        .obControl("Delete AGY CLI", hint: "Removes the installed agy binary from this Mac")
                }
            case .signingIn:
                agyBusy("Opening Google sign-in…")
            case .awaitingCode:
                HStack(spacing: 10) {
                    SecureField("Paste the code from your browser (within 60 s)", text: $agyCode)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { state.submitAgyCode(agyCode); agyCode = "" }
                    Button("Continue") { state.submitAgyCode(agyCode); agyCode = "" }
                        .buttonStyle(OBSecondaryButton())
                        .disabled(agyCode.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            case .verifying:
                agyBusy("Verifying…")
            case .loggingOut:
                agyBusy("Signing out…")
            case .deleting:
                agyBusy("Deleting AGY CLI…")
            case .ready:
                HStack(spacing: 10) {
                    if state.useAgy {
                        Text("Antigravity is your planner.").font(.callout).foregroundStyle(OB.ink2)
                    } else {
                        Button("Use AGY CLI") { state.useAgyModel() }
                            .buttonStyle(OBSecondaryButton())
                            .obControl("Use AGY CLI", hint: "Plans with the Antigravity CLI")
                    }
                    Spacer(minLength: 0)
                    Button("Log out") { state.logoutAgy() }
                        .buttonStyle(OBTextButton())
                        .obControl("Log out", hint: "Signs out of AGY CLI and clears saved credentials")
                    Button("Delete AGY CLI", role: .destructive) { state.deleteAgy() }
                        .buttonStyle(OBTextButton())
                        .obControl("Delete AGY CLI", hint: "Signs out and removes the installed agy binary from this Mac")
                }
            case .failed(let message):
                HStack(spacing: 10) {
                    Text(message).font(.callout).foregroundStyle(OB.ink)
                    Button("Retry") { state.refreshAgy() }.buttonStyle(OBTextButton(accent: true))
                        .obControl("Retry AGY CLI", hint: "Checks AGY CLI installation and sign-in again")
                    if AgyCLI.find() != nil {
                        Button("Delete AGY CLI", role: .destructive) { state.deleteAgy() }
                            .buttonStyle(OBTextButton())
                            .obControl("Delete AGY CLI", hint: "Signs out and removes the installed agy binary from this Mac")
                    }
                }
            }
            HStack(spacing: 8) {
                Text("Screenshots are sent to Google. Use a throwaway account, not your main one.")
                    .font(.callout).foregroundStyle(OB.ink2)
                Button { showAgyHelp.toggle() } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.plain).foregroundStyle(OB.ink2)
                    .obControl("Help with AGY CLI", hint: "Shows how to set up the AGY CLI yourself in Terminal")
                    .popover(isPresented: $showAgyHelp, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Not working here?").font(.headline)
                            Text("Set it up yourself in Terminal:").font(.callout)
                            Text("1. Install it:").font(.callout)
                            Text(AgyCLI.installCommand)
                                .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            Text("2. Run agy and sign in with your Google account.").font(.callout)
                            Text("3. Reopen Swoopdrop and click Use AGY CLI.").font(.callout)
                            Text("Google may refuse some accounts. If so, try another personal Google account.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(16).frame(width: 340, alignment: .leading)
                    }
            }
        }
    }

    @ViewBuilder var modelDetail: some View {
        VStack(alignment: .leading, spacing: 10) {
            if state.demoMode {
                HStack(spacing: 10) {
                    OBStatusTag(on: true, onText: "Demo model")
                    Text(Self.demoLine).font(.callout).foregroundStyle(OB.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Use configured model") { state.useConfiguredModel() }
                    .buttonStyle(OBTextButton(accent: true))
                    .obControl("Use configured model", hint: "Leaves Demo mode and uses the base URL and model above")
            } else {
                HStack {
                    if let status = state.modelsStatus {
                        Text(status).font(.callout).foregroundStyle(OB.ink2)
                    }
                    Spacer(minLength: 0)
                    Button("Just looking? Use the Demo model") {
                        state.useDemoModel()
                        state.applyBrainSettings()
                    }
                    .buttonStyle(OBTextButton(accent: true))
                    .obControl("Just looking? Use the Demo model", hint: "A scripted model with no key and no network, for a first look")
                }
            }
        }
    }

    func agyBusy(_ text: String, bar: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(text).font(.callout).foregroundStyle(OB.ink2)
            }
            if bar && !reduceMotion { ProgressView().progressViewStyle(.linear) }
        }
    }

    @ViewBuilder var keyRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("API key").font(.system(.callout, weight: .semibold)).foregroundStyle(OB.ink2)
                    .frame(width: 72, alignment: .leading)
                if hasKey && !keyDraft.replacing {
                    OBStatusTag(on: true, onText: "Key saved in Keychain")
                    Button("Replace") { keyDraft.beginReplacement() }.buttonStyle(OBTextButton(accent: true))
                        .obControl("Replace key", hint: "Paste a new API key")
                } else {
                    Group {
                        if isStatic {
                            OBFieldLook(text: "Paste your API key (optional for local)", placeholder: true)
                        } else {
                            SecureField("Paste your API key (optional for local)", text: $keyDraft.value)
                                .textFieldStyle(.roundedBorder).font(.body)
                                .onSubmit(saveKey)
                        }
                    }
                    .obControl("API key", hint: "Saved to the login Keychain, never to a file. Return saves it.")
                    Button("Save key", action: saveKey).buttonStyle(OBSecondaryButton()).disabled(!keyDraft.canSave)
                        .obControl("Save key", hint: "Saves the key to the login Keychain")
                }
            }
            if keyDraft.saveFailed {
                Label("Could not save to Keychain. Try again.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(OB.ink)
            }
            Text("Kept as \(BrainLaunch.apiKeyAccount) in your login Keychain for the model.")
                .font(.callout).foregroundStyle(OB.ink2)
        }
    }

    var modelRow: some View {
        HStack(spacing: 10) {
            Text("Model").font(.system(.callout, weight: .semibold)).foregroundStyle(OB.ink2)
                .frame(width: 72, alignment: .leading)
            Group {
                if isStatic {
                    OBFieldLook(text: state.model, mono: true).frame(width: 220)
                } else if !state.availableModels.isEmpty {
                    Picker("", selection: $state.model) {
                        ForEach(state.availableModels + (state.availableModels.contains(state.model) || state.model.isEmpty ? [] : [state.model]), id: \.self) {
                            Text($0).tag($0)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 220)
                    .onChange(of: state.model) { _, _ in
                        state.demoMode = false
                        state.applyBrainSettings()
                    }
                } else {
                    TextField(BrainLaunch.fallbackModel, text: $state.model).font(.system(.body, design: .monospaced))
                        .textFieldStyle(.roundedBorder).frame(width: 220)
                        .onSubmit {
                            state.demoMode = false
                            state.applyBrainSettings()
                        }
                }
            }
            .obControl("Model name", hint: "Model id from /models, or fallback '\(BrainLaunch.fallbackModel)'.")
            Button(state.fetchingModels ? "…" : "Refresh") { state.fetchModels() }
                .buttonStyle(OBSecondaryButton())
                .disabled(state.fetchingModels)
                .obControl("Refresh models", hint: "Fetches available models from /models")
        }
    }

    func saveKey() {
        if keyDraft.save(using: { KeychainStore.save($0, account: BrainLaunch.apiKeyAccount) }) {
            state.keySaved()
        }
    }

    // MARK: - 3. What is sent

    @ViewBuilder var shareStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            // The disclosure itself, word for word (Disclosure.firstRun).
            Text(state.disclosureText)
                .font(.system(.title3, weight: .medium)).foregroundStyle(OB.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .obLabel(state.disclosureText)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14).fill(OB.card))
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2).fill(OB.action).frame(width: 4).padding(.vertical, 14)
                        .accessibilityHidden(true)
                }
            if let new = state.disclosureNewLine {
                Label(new, systemImage: "exclamationmark.circle.fill")
                    .font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
            }
            HStack(spacing: 12) {
                Text("Share").font(.system(.callout, weight: .semibold)).foregroundStyle(OB.ink2)
                OBSegments(label: "Share", options: [(CaptureMode.screen, "Whole screen"), (CaptureMode.app, "Private mode: one app")],
                           selection: $state.captureMode)
            }
            if state.captureMode == .app {
                privateAppRow
                Text(state.sendingText + ".").font(.callout).foregroundStyle(OB.ink2)
            } else {
                Text(Disclosure.privateModeHint + " Turn it on here or later in Settings > Privacy.")
                    .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var privateAppRow: some View {
        HStack(spacing: 10) {
            Text("App to share").font(.system(.callout, weight: .semibold)).foregroundStyle(OB.ink2)
            Group {
                if isStatic {
                    OBFieldLook(text: state.privateApp.isEmpty ? "Pick an app" : state.privateApp, placeholder: state.privateApp.isEmpty,
                                menu: true).frame(width: 220)
                } else {
                    Picker("App to share", selection: $state.privateApp) {
                        Text("Pick an app").tag("")
                        ForEach(apps, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().frame(width: 220)
                }
            }
            .obControl("App to share in Private mode", hint: "Only this app's windows are sent. The rest is blacked out.")
        }
    }

    // MARK: - 4. Permissions

    var axGranted: Bool { previewGrants?[0] ?? perms.accessibility }
    var screenGranted: Bool { previewGrants?[1] ?? perms.screen }
    var micGranted: Bool { previewGrants?[2] ?? (mic.status == .authorized) }
    var speechGranted: Bool {
        if let previewGrants { return previewGrants.count > 3 ? previewGrants[3] : (previewGrants.last ?? false) }
        return speech.status == .authorized
    }
    var grantedCount: Int { [axGranted, screenGranted, micGranted, speechGranted].filter { $0 }.count }

    @ViewBuilder var permissionsStep: some View {
        VStack(spacing: 8) {
            permissionRow(icon: "hand.tap.fill", name: "Accessibility",
                          why: "Press buttons and type for you. Stops the moment you touch the mouse.",
                          granted: axGranted, button: "Open Settings") {
                PermissionsModel.open("Privacy_Accessibility")
            }
            permissionRow(icon: "rectangle.dashed.badge.record", name: "Screen Recording",
                          why: "See your screen, so it knows where to click.",
                          granted: screenGranted, button: "Open Settings") {
                PermissionsModel.open("Privacy_ScreenCapture")
            }
            permissionRow(icon: "mic.fill", name: "Microphone",
                          why: "Hear you while you hold the talk keys.",
                          note: micNote,
                          granted: micGranted, button: mic.status == .notDetermined ? "Allow" : "Open Settings") {
                Task { await mic.resolve { PermissionsModel.open("Privacy_Microphone") } }
            }
            .disabled(mic.requesting)
            permissionRow(icon: "waveform", name: "Speech Recognition",
                          why: "Turn your voice into text on this Mac.",
                          note: speechNote,
                          granted: speechGranted, button: speechButtonTitle) {
                Task { await speech.resolve { PermissionsModel.open("Privacy_SpeechRecognition") } }
            }
            .disabled(speech.requesting)
        }
        Text("Not now? Continue, and turn them on later in Settings > Privacy.")
            .font(.callout).foregroundStyle(OB.ink2).padding(.top, 10)
    }

    var micNote: String? {
        switch mic.status {
        case .denied: return "Turn on Swoopdrop in Privacy & Security > Microphone."
        case .restricted: return "Your Mac restricts microphone access."
        default: return nil
        }
    }

    var speechButtonTitle: String {
        speech.needsOpenSettings ? "Open Settings" : "Allow"
    }

    var speechNote: String? {
        switch speech.status {
        case .denied: return "Turn on Swoopdrop in Privacy & Security > Speech Recognition."
        case .restricted: return "Speech recognition is restricted on this Mac. Check Privacy & Security > Speech Recognition."
        case .notDetermined, .authorized: return nil
        @unknown default: return nil
        }
    }

    func permissionRow(icon: String, name: String, why: String, note: String? = nil, granted: Bool, button: String,
                       action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(OB.ink)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10).fill(OB.surface))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(.title3, weight: .semibold)).foregroundStyle(OB.ink)
                Text(why).font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                if let note { Text(note).font(.system(.callout, weight: .semibold)).foregroundStyle(OB.ink) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            OBStatusTag(on: granted, onText: "Allowed", offText: "Not yet")
                .accessibilityElement(children: .ignore)
                .obLabel("\(name): \(granted ? "allowed" : "not allowed yet")")
            if !granted {
                Button(button, action: action).buttonStyle(OBSecondaryButton())
                    .obControl(button == "Allow" ? "Allow \(name)" : "Open System Settings for \(name)",
                               hint: button == "Allow" ? "macOS asks you once" : "Opens Privacy & Security > \(name). Turn on Swoopdrop there.")
            }
        }
        .padding(flow.step == .permissions ? 11 : 14)
        .background(RoundedRectangle(cornerRadius: 14).fill(OB.card))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(granted ? OB.ok : OB.line, lineWidth: granted ? 1.5 : 1))
    }

    // MARK: - 5. Voice

    @ViewBuilder var voiceStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                if state.wakeGesture == .off {
                    Text("Double-tap is off. Turn it on in Settings > Shortcuts.")
                        .font(.system(.title3, weight: .semibold)).foregroundStyle(OB.ink)
                } else {
                    HStack(spacing: 10) {
                        Text("Double-tap").font(.system(.title3, weight: .semibold)).foregroundStyle(OB.ink)
                        OBKeycap(text: state.wakeGesture == .doubleOption ? "⌥ option" : "⌃ control")
                        Text("to talk, in any app.").font(.system(.title3, weight: .semibold)).foregroundStyle(OB.ink)
                    }
                    Text("Say what you want, then pause. Swoopdrop stops listening by itself.")
                        .font(.callout).foregroundStyle(OB.ink2)
                }
            }
            .accessibilityElement(children: .combine)
            .obLabel("Double-tap \(state.wakeGesture == .doubleOption ? "option" : "control") to talk, in any app. Change it in Settings > Shortcuts.")

            VStack(alignment: .leading, spacing: 8) {
                Label("On-device Speech Recognition", systemImage: "cpu")
                    .font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
                Text("Apple Speech turns speech into text on this Mac. No audio or API key is sent anywhere; only the transcribed text of your request goes to the model.")
                    .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                if !isStatic && !OnDeviceSpeechRecognizer.isOnDeviceSupported(language: state.voiceLanguage) {
                    Text(OnDeviceSpeechError.onDeviceUnsupported(OnDeviceSpeechRecognizer.languageLabel(for: state.voiceLanguage)).localizedDescription)
                        .font(.callout).foregroundStyle(OB.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .obLabel("On-device Speech Recognition. Apple Speech turns speech into text on this Mac.")

            VStack(alignment: .leading, spacing: 10) {
                OBSwitch(title: "Also hold \(state.companion.talk.display) to talk",
                         detail: "Off by default. Hold the keys, speak, release to send.",
                         isOn: $state.holdToTalk,
                         hint: "Turns hold-to-talk on or off. Double-tap works either way.")
                Text("The double-tap needs Accessibility so macOS lets Swoopdrop see the key presses. It only watches for the double-tap and never records what you type.")
                    .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 10) {
                OBSwitch(title: "Also speak replies", detail: "Off by default. Answers are always written on screen; this reads them out loud too.",
                         isOn: $state.voiceOn, hint: "Turns spoken replies on or off. Answers stay written on screen either way.")
                if state.voiceOn {
                    HStack(spacing: 12) {
                        Button { state.playTestReply() } label: {
                            Label("Play a test reply", systemImage: "speaker.wave.2.fill").labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(OBSecondaryButton())
                        .obControl("Play a test reply", hint: "Speaks one sample line in the chosen voice. No microphone needed.")
                        Text("Spoken on this Mac. Nothing leaves it.").font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - 6. Modes

    @ViewBuilder var modesStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                OBChoiceCard(icon: "sparkles", title: "Background",
                             line: "Acts in your apps while you keep working. Your pointer stays put.",
                             footnote: "Default", selected: state.mode == .background) { state.mode = .background }
                OBChoiceCard(icon: "hand.point.up.left.fill", title: "Guide",
                             line: "Explains, points and draws. You do the clicking.",
                             footnote: "Never acts", selected: state.mode == .guide) { state.mode = .guide }
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                OBSwitch(title: "Private mode", detail: "Shares one app you pick. Everything else is blacked out.",
                         isOn: Binding(get: { state.captureMode == .app }, set: { state.captureMode = $0 ? .app : .screen }),
                         hint: "Sends only one app's windows instead of the whole screen")
                if state.captureMode == .app { privateAppRow }
            }
            .padding(flow.step == .permissions ? 11 : 14)
            .background(RoundedRectangle(cornerRadius: 14).fill(OB.card))
            VStack(alignment: .leading, spacing: 10) {
                safetyRow(lead: HStack(spacing: 6) { OBKeycap(text: "esc"); OBKeycap(text: "esc") },
                          text: "Press Esc twice to stop everything, any time.",
                          spoken: "Press Escape twice to stop everything, any time.")
                safetyRow(lead: Image(systemName: "hand.raised.fill").font(.system(size: 20, weight: .semibold)).foregroundStyle(OB.ink),
                          text: state.confirmRisky
                            ? "It asks first only before sends, deletes, purchases, payments and passwords."
                            : "Asking first is off. Turn it on in Settings > Safety.")
            }
        }
    }

    func safetyRow<Lead: View>(lead: Lead, text: String, spoken: String? = nil) -> some View {
        HStack(spacing: 14) {
            lead.frame(width: 108).accessibilityHidden(true)
            Text(text).font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .obLabel(spoken ?? text)
    }

    // MARK: - 7. First try

    @ViewBuilder var firstTryStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Button { runGuide() } label: {
                    Label(guide == .idle ? "Show me" : "Run again", systemImage: "play.fill").labelStyle(.titleAndIcon)
                }
                .buttonStyle(OBSecondaryButton())
                .disabled(guide.running)
                .obControl(guide == .idle ? "Show me" : "Run again",
                           hint: "Swoopdrop searches a practice directory in the picture above. Nothing on your Mac is touched.")
                Text(guide.caption).font(.system(.body, weight: .medium)).foregroundStyle(OB.ink2)
                    .obLabel("Practice: \(guide.caption)")
            }
            HStack(spacing: 10) {
                Button(hasKey ? "Or try a dry run on your own screen" : "Or try \u{201C}\(AppState.instantDemoText)\u{201D} on your screen") {
                    hasKey ? state.runDemo() : state.runInstantDemo()
                }
                .buttonStyle(OBTextButton(accent: true))
                .disabled(!flow.maySend(facts) || state.demo == .running)
                .obControl(hasKey ? "Try a dry run on your own screen" : "Try \(AppState.instantDemoText) on your screen",
                           hint: "Dry run: Swoopdrop looks and plans on your real screen, and clicks nothing. Uses the model you picked.")
                if let line = demoLine { Text(line).font(.callout).foregroundStyle(OB.ink2).lineLimit(2) }
            }
            VStack(spacing: 12) {
                OBSwitch(title: "Open Swoopdrop at login", detail: launchNote,
                         isOn: Binding(get: { launchAtLogin }, set: { on in
                             state.loginItem.set(on)
                             launchAtLogin = state.loginItem.isOn
                             launchNote = state.loginItem.note
                         }), hint: "Starts Swoopdrop when you log in")
                OBSwitch(title: "Remember my recent tasks", detail: "Kept on this Mac. A short summary goes with each request.",
                         isOn: $state.companion.memoryEnabled, hint: "Memory of your recent tasks and stated preferences")
            }
            .padding(flow.step == .permissions ? 11 : 14)
            .background(RoundedRectangle(cornerRadius: 14).fill(OB.card))
            openLine
            Label("You can change all of this in Settings.", systemImage: "gearshape.fill")
                .font(.system(.body, weight: .medium)).foregroundStyle(OB.ink2)
        }
    }

    /// How to open the command box later, also when the menu-bar icon hides behind the notch.
    /// Only a shortcut that works on this Mac is offered; a clash is said plainly.
    var openLine: some View {
        let open = state.workingOpenShortcut
        let fallback = "Open Swoopdrop any time from its menu-bar icon, or open the app again from Finder."
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if let open { OBKeycap(text: open.display) }
                Text(open == nil ? fallback : "opens Swoopdrop from any app, even when its menu-bar icon is hidden.")
                    .font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = state.openShortcutNote {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(OB.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .obLabel((open.map { "Press \($0.words) to open Swoopdrop from any app, even when its menu-bar icon is hidden." }
                  ?? fallback) + (state.openShortcutNote.map { " " + $0 } ?? ""))
    }

    var demoLine: String? {
        switch state.demo {
        case .idle: return nil
        case .running: return state.brainNote ?? "Planning on your screen"
        case .done(let n, _): return state.demoInstant ? "Ran instantly. Dry run, nothing moved." : "Planned \(n) step\(n == 1 ? "" : "s"). Nothing was clicked."
        case .failed(let why): return why
        }
    }

    func runGuide() {
        guideTask?.cancel()
        guideTask = Task { @MainActor in
            for phase in GuidePhase.script {
                withAnimation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.8)) { guide = phase }
                AccessibilityNotification.Announcement(phase.caption).post()
                do { try await Task.sleep(for: .milliseconds(reduceMotion ? 700 : 1100)) } catch { return }
            }
            if state.voiceOn { state.playTestReply("Found one result: Jev Lindqvist.") }
        }
    }

    // MARK: - Hero art

    @ViewBuilder var hero: some View {
        ZStack {
            OB.sky(scheme)
            switch flow.step {
            case .welcome: EmptyView()
            case .model: ProviderConstellation(selected: selectedProviderID)
            case .share: ShareArt(recipients: state.shownRecipients, privateApp: state.captureMode == .app ? (state.sharedApp ?? "One app") : nil)
            case .permissions: PermissionsArt(granted: [axGranted, screenGranted, micGranted, speechGranted])
            case .voice: VoiceArt()
            case .modes: ModesArt()
            case .firstTry: PracticeStage(phase: guide)
            }
        }
    }
}

// MARK: - The practice run

/// The scripted first try: Background mode on a practice directory drawn in
/// the window. No model, no capture, no event is posted.
enum GuidePhase: Int, CaseIterable {
    case idle, asked, clickField, typing, pressSearch, done

    static let script: [GuidePhase] = [.asked, .clickField, .typing, .pressSearch, .done]

    var running: Bool { self != .idle && self != .done }

    var caption: String {
        switch self {
        case .idle: return "Watch it search a practice app."
        case .asked: return "You said: search the directory for Jev."
        case .clickField: return "Clicking the search field"
        case .typing: return "Typing Jev"
        case .pressSearch: return "Pressing Search"
        case .done: return "Done. Your pointer never moved."
        }
    }
}

// MARK: - Environment

private struct OnboardingStaticKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// True while rendering onboarding to PNG: AppKit-backed controls are
    /// drawn as lookalikes, which ImageRenderer can draw.
    var onboardingStatic: Bool {
        get { self[OnboardingStaticKey.self] }
        set { self[OnboardingStaticKey.self] = newValue }
    }
}

/// A text field or menu drawn in SwiftUI (PNG renderer only).
struct OBFieldLook: View {
    let text: String
    var placeholder = false
    var mono = false
    var menu = false
    var body: some View {
        HStack {
            Text(text).font(mono ? .system(.body, design: .monospaced) : .body)
                .foregroundStyle(placeholder ? OB.ink2 : OB.ink).lineLimit(1)
            Spacer(minLength: 4)
            if menu { Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(OB.ink2) }
        }
        .padding(.horizontal, 8).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6).fill(OB.surface))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(OB.line, lineWidth: 1))
    }
}
