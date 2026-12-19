import Foundation
import SwoopdropCore

/// Listens for the wake phrase on its own on-device recognizer. Partial transcripts are
/// matched and thrown away; nothing is stored or sent. Call from the main thread.
public final class WakeListener {
    public enum State: Equatable { case off, waiting, paused }
    public private(set) var state: State = .off
    public var onWake: (() -> Void)?
    public var onUnavailable: ((String) -> Void)?
    public var language = ""

    private let recognizer: SpeechTranscribing
    private let recycleAfter: TimeInterval
    private let retryDelay: TimeInterval
    private var recycleTimer: Timer?

    public init(recognizer: SpeechTranscribing, recycleAfter: TimeInterval = 30, retryDelay: TimeInterval = 2) {
        self.recognizer = recognizer
        self.recycleAfter = recycleAfter
        self.retryDelay = retryDelay
    }

    public func start() {
        guard state == .off else { return }
        state = .waiting
        listen()
    }

    public func stop() async {
        guard state != .off else { return }
        state = .off
        await halt()
    }

    /// Releases the microphone but stays enabled. Await this before normal listening starts.
    public func pause() async {
        guard state == .waiting else { return }
        state = .paused
        await halt()
    }

    public func resume() {
        guard state == .paused else { return }
        state = .waiting
        listen()
    }

    private func listen() {
        guard state == .waiting, !recognizer.running else { return }
        recognizer.onLevel = nil
        recognizer.onPartial = { [weak self] text in self?.heard(text) }
        recognizer.onError = { [weak self] _ in self?.recycle(after: self?.retryDelay ?? 0) }
        do {
            try recognizer.start(language: language)
        } catch {
            state = .off
            onUnavailable?(error.localizedDescription)
            return
        }
        recycleTimer = Timer.scheduledTimer(withTimeInterval: recycleAfter, repeats: false) { [weak self] _ in
            self?.recycle(after: 0)
        }
    }

    private func heard(_ text: String) {
        guard state == .waiting, WakePhrase.matches(text) else { return }
        state = .paused
        Task { [weak self] in
            guard let self else { return }
            await self.halt()
            self.onWake?()
        }
    }

    private func recycle(after delay: TimeInterval) {
        guard state == .waiting else { return }
        recycleTimer?.invalidate()
        recycleTimer = nil
        Task { [weak self] in
            guard let self else { return }
            _ = await self.recognizer.stop()
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard self.state == .waiting else { return }
            self.listen()
        }
    }

    private func halt() async {
        recycleTimer?.invalidate()
        recycleTimer = nil
        recognizer.onPartial = nil
        recognizer.onError = nil
        _ = await recognizer.stop()
    }
}
