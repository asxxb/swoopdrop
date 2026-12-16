import AppKit
import AudioToolbox
import AVFoundation
import Combine
import Foundation
import os
import Speech

/// RMS level in 0...1 (dBFS -50...0 mapped linearly), drives the listening rings.
public enum AudioLevel {
    public static func rms(_ s: [Int16]) -> Double {
        guard !s.isEmpty else { return 0 }
        var sum = 0.0
        for v in s { let f = Double(v) / 32768; sum += f * f }
        return (sum / Double(s.count)).squareRoot()
    }

    public static func level(_ s: [Int16]) -> Double {
        let r = rms(s)
        guard r > 0 else { return 0 }
        let db = 20 * log10(r)
        return min(1, max(0, (db + 50) / 50))
    }

    public static func level(buffer: AVAudioPCMBuffer) -> Double {
        let n = Int(buffer.frameLength)
        guard n > 0 else { return 0 }
        let r: Double
        if let f = buffer.floatChannelData {
            var sum = 0.0
            for i in 0..<n { let v = Double(f[0][i]); sum += v * v }
            r = (sum / Double(n)).squareRoot()
        } else if let s = buffer.int16ChannelData {
            var sum = 0.0
            for i in 0..<n { let v = Double(s[0][i]) / 32768.0; sum += v * v }
            r = (sum / Double(n)).squareRoot()
        } else {
            return 0
        }
        guard r > 0 else { return 0 }
        return min(1, max(0, (20 * log10(r) + 50) / 50))
    }
}

/// Request access without opening an audio stream.
@MainActor
public final class MicrophonePermission: ObservableObject {
    @Published public private(set) var status: AVAuthorizationStatus
    @Published public private(set) var requesting = false
    private let readStatus: () -> AVAuthorizationStatus
    private let request: () async -> Bool

    public convenience init() {
        self.init(readStatus: { AVCaptureDevice.authorizationStatus(for: .audio) },
                  request: { await AVCaptureDevice.requestAccess(for: .audio) })
    }

    init(readStatus: @escaping () -> AVAuthorizationStatus, request: @escaping () async -> Bool) {
        self.readStatus = readStatus
        self.request = request
        status = readStatus()
    }

    public func refresh() {
        let current = readStatus()
        if current != status { status = current }
    }

    public func resolve(openSettings: () -> Void) async {
        guard !requesting else { return }
        refresh()
        guard status == .notDetermined else {
            openSettings()
            return
        }
        requesting = true
        defer { requesting = false }
        _ = await request()
        refresh()
    }
}

/// Speech Recognition permission helper (no recognizer or audio stream opened).
public final class SpeechRecognitionPermission: ObservableObject {
    @Published public private(set) var status: SFSpeechRecognizerAuthorizationStatus
    @Published public private(set) var requesting = false
    private let readStatus: () -> SFSpeechRecognizerAuthorizationStatus
    private let requestOnMain: () async -> SFSpeechRecognizerAuthorizationStatus
    private let activateApp: @MainActor () -> Void

    public convenience init() {
        self.init(
            readStatus: { SFSpeechRecognizer.authorizationStatus() },
            activateApp: { NSApp.activate(ignoringOtherApps: true) },
            request: {
                await withCheckedContinuation { cont in
                    @MainActor func startRequest() {
                        NSApp.activate(ignoringOtherApps: true)
                        SFSpeechRecognizer.requestAuthorization { st in
                            DispatchQueue.main.async {
                                SpeechRecognitionPermission.logStatus(context: "requestAuthorization-callback", status: st)
                                cont.resume(returning: st)
                            }
                        }
                    }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            startRequest()
                        }
                    }
                }
            }
        )
    }

    public init(
        readStatus: @escaping () -> SFSpeechRecognizerAuthorizationStatus,
        activateApp: @MainActor @escaping () -> Void = {},
        request: @escaping () async -> SFSpeechRecognizerAuthorizationStatus
    ) {
        self.readStatus = readStatus
        self.activateApp = activateApp
        self.requestOnMain = request
        status = readStatus()
    }

    public static func statusName(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "notDetermined"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .authorized: return "authorized"
        @unknown default: return "unknown(\(status.rawValue))"
        }
    }

    private static let logger = Logger(subsystem: "com.swoopdrop.app", category: "SpeechRecognition")

    public static func logStatus(
        context: String,
        status: SFSpeechRecognizerAuthorizationStatus = SFSpeechRecognizer.authorizationStatus(),
        sink: ((String) -> Void)? = nil
    ) {
        let line = "Swoopdrop: Speech Recognition status [\(context)]: \(statusName(status)) (\(status.rawValue))"
        if let sink {
            sink(line)
        } else {
            logger.notice("\(line, privacy: .public)")
            fputs(line + "\n", stderr)
        }
    }

    /// True only for final denials where macOS will not re-prompt.
    public var needsOpenSettings: Bool {
        status == .denied || status == .restricted
    }

    public func refresh() {
        let current = readStatus()
        if current != status { status = current }
    }

    @discardableResult
    public func refreshAndLog(context: String, sink: ((String) -> Void)? = nil) -> SFSpeechRecognizerAuthorizationStatus {
        refresh()
        Self.logStatus(context: context, status: status, sink: sink)
        return status
    }

    /// Calls `SFSpeechRecognizer.requestAuthorization` on the main thread with the
    /// app active whenever `status == .notDetermined`. Treats `.denied` and
    /// `.restricted` as final (never re-prompts).
    @MainActor
    @discardableResult
    public func requestAccessIfNeeded() async -> SFSpeechRecognizerAuthorizationStatus {
        refresh()
        guard status == .notDetermined else { return status }
        guard !requesting else { return status }
        requesting = true
        defer { requesting = false }
        let answer: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { cont in
            DispatchQueue.main.async {
                self.activateApp()
                Task { @MainActor in
                    let st = await self.requestOnMain()
                    cont.resume(returning: st)
                }
            }
        }
        if answer != status { status = answer }
        refresh()
        return status
    }

    /// UI button action:
    /// - `.notDetermined`: activate app and request authorization on the main thread.
    /// - `.denied` or `.restricted`: open System Settings guidance.
    /// - `.authorized`: already allowed; does nothing.
    @MainActor
    public func resolve(openSettings: () -> Void) async {
        guard !requesting else { return }
        refresh()
        switch status {
        case .notDetermined:
            _ = await requestAccessIfNeeded()
        case .denied, .restricted:
            openSettings()
        case .authorized:
            return
        @unknown default:
            return
        }
    }
}

/// Errors raised before or during strict on-device speech recognition.
public enum OnDeviceSpeechError: Error, LocalizedError, Equatable, Sendable {
    case permissionDenied
    case restricted
    case permissionNotDetermined
    case unavailable(String)
    case onDeviceUnsupported(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Open Settings > Speech Recognition."
        case .restricted:
            return "Restricted: Open Settings > Speech."
        case .permissionNotDetermined:
            return "Allow Speech Recognition in Privacy & Security to talk."
        case .unavailable(let lang):
            return "On-device speech recognition is unavailable for \(lang) right now."
        case .onDeviceUnsupported(let lang):
            return "On-device speech recognition is not supported for \(lang) on this Mac."
        }
    }
}

/// Abstract push-to-talk speech recognizer for the app and tests.
public protocol SpeechTranscribing: AnyObject {
    var deviceID: UInt32? { get set }
    var onPartial: ((String) -> Void)? { get set }
    var onLevel: ((Double) -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    var running: Bool { get }
    func start(language: String) throws
    func stop() async -> String
}

/// Backing driver interface so tests can verify strict on-device flags, partial
/// streaming, ~1 s timeout fallback, and cleanup without hardware or Speech daemon XPC.
public protocol OnDeviceRecognitionSession: AnyObject {
    var isAvailable: Bool { get }
    var supportsOnDeviceRecognition: Bool { get }
    var usedRequiresOnDeviceRecognition: Bool { get }
    func start(
        onPartial: @escaping @Sendable (String) -> Void,
        onFinal: @escaping @Sendable (String) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) throws
    func append(_ buffer: AVAudioPCMBuffer)
    func endAudio()
    func stopAndRelease()
}

/// Audio input interface so tests can assert the audio engine stops immediately on release.
public protocol SpeechAudioEngine: AnyObject {
    var isRunning: Bool { get }
    func start(deviceID: UInt32?, onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws
    func stop()
}

final class AVSpeechAudioEngineDriver: SpeechAudioEngine {
    private var engine: AVAudioEngine?
    var isRunning: Bool { engine?.isRunning ?? false }

    func start(deviceID: UInt32?, onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        let eng = AVAudioEngine()
        let input = eng.inputNode
        if var id = deviceID, let unit = input.audioUnit {
            _ = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                     &id, UInt32(MemoryLayout<UInt32>.size))
        }
        let fmt = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { buf, _ in onBuffer(buf) }
        do {
            try eng.start()
            engine = eng
        } catch {
            input.removeTap(onBus: 0)
            eng.stop()
            throw error
        }
    }

    func stop() {
        guard let eng = engine else { return }
        eng.inputNode.removeTap(onBus: 0)
        eng.stop()
        engine = nil
    }
}

final class AppleSFSpeechSession: OnDeviceRecognitionSession {
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private(set) var usedRequiresOnDeviceRecognition = false

    var isAvailable: Bool { recognizer?.isAvailable ?? false }
    var supportsOnDeviceRecognition: Bool { recognizer?.supportsOnDeviceRecognition ?? false }

    init(locale: Locale) {
        self.recognizer = SFSpeechRecognizer(locale: locale)
    }

    func start(
        onPartial: @escaping @Sendable (String) -> Void,
        onFinal: @escaping @Sendable (String) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) throws {
        guard let recognizer else { return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        // Never allow network fallback to Apple servers.
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        usedRequiresOnDeviceRecognition = req.requiresOnDeviceRecognition
        request = req
        task = recognizer.recognitionTask(with: req) { result, error in
            if let result {
                let text = result.bestTranscription.formattedString
                if result.isFinal {
                    onFinal(text)
                } else {
                    onPartial(text)
                }
            } else if let error {
                onFailure(error.localizedDescription)
            }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        request?.append(buffer)
    }

    func endAudio() {
        request?.endAudio()
    }

    func stopAndRelease() {
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        recognizer = nil
    }
}

/// On-device push-to-talk recognizer backed by Apple `SFSpeechRecognizer`.
/// Streams partial transcripts while held, never falls back to server recognition,
/// falls back to the best partial if finalization takes > ~1 s on release, and
/// tears down engine/tap/recognizer completely when released.
public final class OnDeviceSpeechRecognizer: SpeechTranscribing {
    public var deviceID: UInt32?
    public var onPartial: ((String) -> Void)?
    public var onLevel: ((Double) -> Void)?
    public var onError: ((String) -> Void)?
    public var finalTimeout: TimeInterval = 1.0
    public private(set) var running = false
    public private(set) var latestPartial = ""

    private let readAuthStatus: () -> SFSpeechRecognizerAuthorizationStatus
    private let makeSession: (Locale) -> OnDeviceRecognitionSession
    private let makeEngine: () -> SpeechAudioEngine

    private var activeSession: OnDeviceRecognitionSession?
    private var activeEngine: SpeechAudioEngine?
    private var finalWaiter: CheckedContinuation<String?, Never>?
    private var finalResult: String?
    private var finished = false

    public convenience init(finalTimeout: TimeInterval = 1.0) {
        self.init(
            finalTimeout: finalTimeout,
            readAuthStatus: { SFSpeechRecognizer.authorizationStatus() },
            makeSession: { AppleSFSpeechSession(locale: $0) },
            makeEngine: { AVSpeechAudioEngineDriver() }
        )
    }

    public init(
        finalTimeout: TimeInterval = 1.0,
        readAuthStatus: @escaping () -> SFSpeechRecognizerAuthorizationStatus,
        makeSession: @escaping (Locale) -> OnDeviceRecognitionSession,
        makeEngine: @escaping () -> SpeechAudioEngine
    ) {
        self.finalTimeout = finalTimeout
        self.readAuthStatus = readAuthStatus
        self.makeSession = makeSession
        self.makeEngine = makeEngine
    }

    public static func locale(for language: String) -> Locale {
        let code = language.trimmingCharacters(in: .whitespacesAndNewlines)
        return code.isEmpty ? .current : Locale(identifier: code)
    }

    public static func languageLabel(for language: String) -> String {
        let code = language.trimmingCharacters(in: .whitespacesAndNewlines)
        if code.isEmpty {
            return Locale.current.localizedString(forIdentifier: Locale.current.identifier) ?? "the current language"
        }
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    public static func isOnDeviceSupported(language: String) -> Bool {
        let r = SFSpeechRecognizer(locale: locale(for: language))
        return r?.supportsOnDeviceRecognition == true
    }

    public func start(language: String) throws {
        guard !running else { return }
        switch readAuthStatus() {
        case .authorized: break
        case .denied: throw OnDeviceSpeechError.permissionDenied
        case .restricted: throw OnDeviceSpeechError.restricted
        case .notDetermined: throw OnDeviceSpeechError.permissionNotDetermined
        @unknown default: throw OnDeviceSpeechError.unavailable(Self.languageLabel(for: language))
        }

        let loc = Self.locale(for: language)
        let label = Self.languageLabel(for: language)
        let session = makeSession(loc)
        guard session.isAvailable else {
            throw OnDeviceSpeechError.unavailable(label)
        }
        guard session.supportsOnDeviceRecognition else {
            throw OnDeviceSpeechError.onDeviceUnsupported(label)
        }

        latestPartial = ""
        finalResult = nil
        finished = false

        try session.start(
            onPartial: { [weak self] text in
                DispatchQueue.main.async {
                    guard let self, !self.finished else { return }
                    let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleaned.isEmpty else { return }
                    self.latestPartial = cleaned
                    self.onPartial?(cleaned)
                }
            },
            onFinal: { [weak self] text in
                DispatchQueue.main.async {
                    guard let self else { return }
                    let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.completeFinal(cleaned.isEmpty ? self.latestPartial : cleaned)
                }
            },
            onFailure: { [weak self] msg in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.finalWaiter != nil {
                        self.completeFinal(self.latestPartial)
                    } else if self.running {
                        self.onError?(msg)
                    }
                }
            }
        )
        guard session.usedRequiresOnDeviceRecognition else {
            session.stopAndRelease()
            throw OnDeviceSpeechError.onDeviceUnsupported(label)
        }

        let engine = makeEngine()
        do {
            try engine.start(deviceID: deviceID) { [weak self, weak session] buf in
                session?.append(buf)
                let lv = AudioLevel.level(buffer: buf)
                DispatchQueue.main.async {
                    guard let self, self.running else { return }
                    self.onLevel?(lv)
                }
            }
        } catch {
            session.stopAndRelease()
            throw error
        }

        activeSession = session
        activeEngine = engine
        running = true
    }

    private func completeFinal(_ text: String) {
        guard !finished else { return }
        finished = true
        finalResult = text
        if let w = finalWaiter {
            finalWaiter = nil
            w.resume(returning: text)
        }
    }

    public func stop() async -> String {
        guard running || activeEngine != nil || activeSession != nil else { return "" }
        running = false
        activeEngine?.stop()
        activeEngine = nil

        guard let session = activeSession else { return latestPartial }
        session.endAudio()

        let result: String
        if let f = finalResult {
            result = f
        } else if !finished {
            let waited = await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
                finalWaiter = cont
                DispatchQueue.main.asyncAfter(deadline: .now() + finalTimeout) { [weak self] in
                    guard let self, let pending = self.finalWaiter else { return }
                    self.finalWaiter = nil
                    pending.resume(returning: nil)
                }
            }
            result = waited ?? latestPartial
        } else {
            result = latestPartial
        }

        finished = true
        session.stopAndRelease()
        activeSession = nil
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
