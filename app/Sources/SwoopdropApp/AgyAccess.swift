import AppKit
import Foundation
import SwoopdropCore

enum AgyStatus: Equatable {
    case unknown, checking, notInstalled, installing, needsLogin, ready
    case signingIn, awaitingCode, verifying
    case failed(String)
}

extension AppState {
    /// Runs a program off the main thread; returns the exit code (nil if it could not start or timed out).
    private func runTool(_ path: String, _ args: [String], timeout: TimeInterval,
                         done: @escaping (Int32?) -> Void) {
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return done(nil) }
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            p.waitUntilExit()
            killer.cancel()
            done(p.terminationReason == .exit ? p.terminationStatus : nil)
        }
    }

    /// Installed? Signed in? If agy asks for sign-in, the paste box appears right away.
    func refreshAgy() {
        guard let agy = AgyCLI.find() else {
            agyStatus = .notInstalled
            if useAgy { useAgy = false; applyBrainSettings() }
            return
        }
        agyStatus = .checking
        runAgyAuth(agy)
    }

    /// The "Sign in with Google" button: same single process, shown as signing in.
    func beginAgyLogin() {
        guard let agy = AgyCLI.find() else { return }
        agyStatus = .signingIn
        runAgyAuth(agy)
    }

    /// One `agy -p` process kept alive so a pasted code reaches the same login.
    private func runAgyAuth(_ agy: String) {
        agyLogin?.cancel()
        let login = AgyLogin()
        login.onURL = { [weak self, weak login] url in
            DispatchQueue.main.async {
                guard let self, self.agyLogin === login else { return }
                self.agyLoginURL = url
                self.agyStatus = .awaitingCode
            }
        }
        login.onFinish = { [weak self, weak login] ok in
            DispatchQueue.main.async {
                guard let self, self.agyLogin === login else { return }  // ignore a cancelled old process
                self.agyLogin = nil
                switch (ok, self.agyStatus) {
                case (true, _): self.agyStatus = .ready
                case (false, .awaitingCode), (false, .verifying):
                    self.agyStatus = .failed("Sign-in didn't finish. Try again.")
                default: self.agyStatus = .needsLogin
                }
            }
        }
        agyLogin = login
        if !login.start(agy: agy) { agyStatus = .failed("Could not start agy."); return }
        // If agy neither answers nor asks for sign-in, stop waiting.
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak login, weak self] in
            if let self, self.agyStatus == .checking || self.agyStatus == .signingIn { login?.cancel() }
        }
    }

    func submitAgyCode(_ code: String) {
        agyStatus = .verifying
        agyLogin?.submit(code: code)
    }

    func installAgy() {
        agyStatus = .installing
        runTool("/bin/zsh", ["-lc", AgyCLI.installCommand], timeout: 300) { code in
            DispatchQueue.main.async {
                if code == 0 { self.refreshAgy() } else { self.agyStatus = .failed("Install failed. Try the command in Terminal.") }
            }
        }
    }

    /// Switch the planner to the Antigravity CLI.
    func useAgyModel() {
        demoMode = false
        useAgy = true
        applyBrainSettings()
        startAgyUsageUpdates()
    }

    /// Checks usage now and every 5 minutes while AGY is in use; safe to call repeatedly.
    func startAgyUsageUpdates() {
        agyUsageTimer?.invalidate()
        guard useAgy else { agyUsageTimer = nil; agyQuota = []; return }
        refreshAgyUsage()
        agyUsageTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            self?.refreshAgyUsage()
        }
    }

    /// Reads `agy -p "/usage"` (instant, no model call) into `agyQuota`.
    func refreshAgyUsage() {
        guard useAgy, let agy = AgyCLI.find() else { agyQuota = []; return }
        DispatchQueue.global().async { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: agy)
            p.arguments = ["-p", "/usage"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            do { try p.run() } catch { return }
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: killer)
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            killer.cancel()
            let quota = AgyUsage.parse(String(decoding: data, as: UTF8.self))
            DispatchQueue.main.async {
                guard let self, self.useAgy else { return }
                if !quota.isEmpty { self.agyQuota = quota }
            }
        }
    }
}

/// One `agy -p` run: reads the auth URL from its output, feeds the pasted code to its stdin.
final class AgyLogin {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private var buffer = ""
    private var urlSent = false
    var onURL: ((URL) -> Void)?
    var onFinish: ((Bool) -> Void)?

    func start(agy: String) -> Bool {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        process.arguments = ["-q", "/dev/null", agy, "-p", "reply with ok"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty else { return }
            self?.consume(String(decoding: data, as: UTF8.self))
        }
        process.terminationHandler = { [weak self] p in
            self?.output.fileHandleForReading.readabilityHandler = nil
            self?.onFinish?(p.terminationReason == .exit && p.terminationStatus == 0)
        }
        do { try process.run(); return true } catch { return false }
    }

    private func consume(_ text: String) {
        lock.lock()
        buffer += text
        let snapshot = buffer
        let done = urlSent
        lock.unlock()
        // "Waiting for authentication" prints after the URL, so the URL line is complete by then.
        guard !done, snapshot.contains("Waiting for authentication"),
              let line = snapshot.split(separator: "\n").first(where: { $0.contains("https://accounts.google.com/") }),
              let r = line.range(of: "https://accounts.google.com/"),
              let url = URL(string: String(line[r.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines))
        else { return }
        lock.lock(); urlSent = true; lock.unlock()
        onURL?(url)
    }

    func submit(code: String) {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, process.isRunning else { return }
        input.fileHandleForWriting.write(Data((c + "\n").utf8))
    }

    func cancel() { if process.isRunning { process.terminate() } }
}
