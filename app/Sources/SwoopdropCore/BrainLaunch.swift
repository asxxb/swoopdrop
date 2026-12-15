import Foundation

/// Pure logic for starting the local brain from the app: endpoint base URL,
/// single Keychain API key (shared by planner and STT), model spec, /models
/// parsing, and what to tell the user when it fails.
/// The process itself lives in SwoopdropClient/BrainProcess.swift.
public enum BrainLaunch {
    /// Single Keychain account for the OpenAI-compatible planner and STT.
    public static let apiKeyAccount = "OPENAI_COMPATIBLE_API_KEY"
    public static let defaultBaseURL = "http://localhost:8000/v1"
    public static let fallbackModel = "default"
    public static let demoSpec = "fake:demo"

    /// What a change of base URL, model or key does to a running setup.
    public enum SettingsChange: Equatable, Sendable {
        /// Nothing is connected (first run): the next connect uses the new settings.
        case nothing
        /// A brain someone else started: reopen the session (re-applies the mode; Demo = dry run).
        case reconnect
        /// The brain the app started: stop it and start it again with the new settings and key.
        case restart
    }

    public static func settingsChange(brainRunning: Bool, sessionOpen: Bool) -> SettingsChange {
        if brainRunning { return .restart }
        return sessionOpen ? .reconnect : .nothing
    }

    /// The mode a session really gets. Demo mode is always a dry run (its
    /// script would click and type blindly) or Guide (which never acts), and
    /// Drive needs consent.
    public static func effectiveMode(requested: InputMode, demo: Bool, driveConsent: Bool) -> InputMode {
        if demo { return requested == .guide ? .guide : .dryRun }
        if requested == .drive && !driveConsent { return .background }
        return requested
    }

    /// Trim whitespace and trailing slashes; fall back to `defaultBaseURL` when empty.
    public static func normalizedBaseURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s.isEmpty ? defaultBaseURL : s
    }

    /// `<baseURL>/models` when `baseURL` is a valid http(s) URL without credentials.
    public static func modelsURL(baseURL: String) -> URL? {
        let normalized = normalizedBaseURL(baseURL)
        guard let components = URLComponents(string: normalized),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.fragment == nil,
              let base = components.url
        else { return nil }
        return base.appendingPathComponent("models")
    }

    /// Parse `/models` JSON (`{"data": [{"id": "..."}]}` or string/id array) into unique non-empty ids.
    public static func parseModelsPayload(_ data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let items: [Any]
        if let dict = json as? [String: Any], let arr = dict["data"] as? [Any] {
            items = arr
        } else if let arr = json as? [Any] {
            items = arr
        } else {
            return []
        }
        var out: [String] = []
        for item in items {
            let id: String?
            if let s = item as? String {
                id = s
            } else if let obj = item as? [String: Any] {
                id = obj["id"] as? String
            } else {
                id = nil
            }
            if let t = id?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, !out.contains(t) {
                out.append(t)
            }
        }
        return out
    }

    /// Chosen model when non-empty, else the first fetched model, else `fallbackModel`.
    public static func resolvedModel(_ model: String, fetched: [String]) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return fetched.first ?? fallbackModel
    }

    /// Environment for the brain the app starts: the app's own environment,
    /// plus the Keychain key (child process only; never arguments, files or
    /// the WebSocket), plus the key name (never value) so the brain can say
    /// where its key came from, plus the configured OpenAI-compatible base URL,
    /// plus the exit-with-app switch.
    public static func childEnvironment(base: [String: String], keys: [String: String],
                                        baseURL: String? = nil) -> [String: String] {
        var env = base
        let given = keys.filter { !$0.value.isEmpty }
        for (k, v) in given { env[k] = v }
        if let raw = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let normalized = normalizedBaseURL(raw)
            if let c = URLComponents(string: normalized), c.user == nil, c.password == nil {
                env["SWOOPDROP_OPENAI_COMPATIBLE_BASE_URL"] = normalized
            }
        }
        env["SWOOPDROP_APP_KEYS"] = given.keys.sorted().joined(separator: ",")
        env["SWOOPDROP_EXIT_WITH_APP"] = "1"
        env["PYTHONUNBUFFERED"] = "1"
        return env
    }

    /// In-memory fingerprint of the keys and base URL a brain was started with,
    /// so a change restarts it. Hasher is seeded per process; never persisted.
    public static func fingerprint(_ keys: [String: String], baseURL: String = "") -> Int {
        var h = Hasher()
        for (k, v) in keys.filter({ !$0.value.isEmpty }).sorted(by: { $0.key < $1.key }) {
            h.combine(k)
            h.combine(v)
        }
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { h.combine(normalizedBaseURL(trimmed)) }
        return h.finalize()
    }

    /// Plain words when the app talks to a brain it did not start: keys saved
    /// in the app are not pushed to it.
    public static func externalBrainNote(brainURL: String, keySaved: Bool) -> String {
        var note = "Using the brain already running at \(brainURL)."
        if keySaved {
            note += " Your API key is saved in Swoopdrop, but this brain was started outside the app and uses its own environment (\(apiKeyAccount))."
        }
        return note
    }

    /// Scrub key values and common token shapes from text shown in the UI.
    public static func redact(_ text: String, secrets: [String]) -> String {
        var t = text
        for s in secrets where s.count >= 8 { t = t.replacingOccurrences(of: s, with: "[redacted]") }
        let patterns = [(#"\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=\-]{6,}"#, "$1 [redacted]"),
                        (#"\bsk-[A-Za-z0-9_\-]{8,}"#, "[redacted]"),
                        (#"\bAIza[0-9A-Za-z_\-]{30,}"#, "[redacted]"),
                        (#"([?&](?:key|api[_-]?key|access[_-]?token|token)=)[^&\s"']+"#, "$1[redacted]")]
        for (p, r) in patterns {
            t = t.replacingOccurrences(of: p, with: r, options: [.regularExpression, .caseInsensitive])
        }
        return t
    }

    /// "gpt-4o" -> "openai-compatible:gpt-4o", or "fake:demo" in Demo mode.
    public static func spec(model: String, demo: Bool = false) -> String {
        if demo { return demoSpec }
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return "openai-compatible:\(m.isEmpty ? fallbackModel : m)"
    }

    /// An absolute WebSocket endpoint from the app's Brain settings.
    public static func sessionURL(_ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), ["ws", "wss"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.fragment == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true
        else { return nil }
        return components.url
    }

    /// Host and port when the brain URL points at this Mac (the only case the app starts a brain).
    public static func localEndpoint(_ urlString: String) -> (host: String, port: Int)? {
        guard let u = URL(string: urlString), let host = u.host?.lowercased(),
              ["127.0.0.1", "localhost", "::1"].contains(host) else { return nil }
        return (host == "localhost" ? "127.0.0.1" : host, u.port ?? 8765)
    }

    /// Where `make app` / `scripts/install.sh` recorded the brain.
    public struct Install: Codable, Equatable, Sendable {
        public var python: String?
        public var root: String?
        public init(python: String? = nil, root: String? = nil) {
            self.python = python
            self.root = root
        }
    }

    public struct Command: Equatable, Sendable {
        public var executable: String
        public var arguments: [String]
        /// True for the brain shipped inside Swoopdrop.app (the DMG build).
        public var bundled = false
    }

    /// The brain shipped inside Swoopdrop.app by scripts/build_dmg.sh: a
    /// relocatable CPython with the pinned brain in its site-packages.
    public static let bundledBrainDir = "Contents/Resources/brain"
    public static func bundledPython(bundlePath: String) -> String {
        bundlePath + "/" + bundledBrainDir + "/python/bin/python3"
    }

    /// Flags for the bundled interpreter: -I isolates it from the user's
    /// Python (no PYTHON* variables, user site-packages or current folder on
    /// the path), -B never writes bytecode into the signed bundle (it ships
    /// compiled), -u keeps the log unbuffered (-I ignores PYTHONUNBUFFERED).
    public static let bundledFlags = ["-I", "-B", "-u"]

    public enum LaunchError: Error, Equatable {
        case notInstalled
    }

    /// The repo root when the app runs from `<root>/app/build/Swoopdrop.app`.
    public static func rootNextTo(bundlePath: String) -> String {
        URL(fileURLWithPath: bundlePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().path
    }

    /// Voice settings for the brain the app starts. `local` keeps the audio on
    /// this Mac: speech-to-text goes to a Whisper server on 127.0.0.1 (the
    /// brain refuses any other host). `language` is an ISO 639-1 code, "" =
    /// detect. Command and setting names stay English whatever it is.
    public struct Voice: Equatable, Sendable {
        public var local: Bool
        public var language: String
        public init(local: Bool = false, language: String = "") {
            self.local = local
            self.language = language
        }

        public static let localSTT = "whisper-local"
        public static let localURL = "http://127.0.0.1:8178/v1"

        /// Shown in Settings > Voice; English names, codes as Whisper takes them.
        public static let languages: [(code: String, name: String)] = [
            ("", "Detect automatically"), ("en", "English"), ("es", "Spanish"), ("fr", "French"),
            ("de", "German"), ("pt", "Portuguese (Brazil)"), ("ar", "Arabic"), ("hi", "Hindi"),
            ("zh", "Chinese"), ("ja", "Japanese"), ("ko", "Korean"), ("ru", "Russian"),
        ]

        /// Extra `serve` arguments. Only known codes pass, so a stored value
        /// can never inject another flag.
        public var serveArguments: [String] {
            var out: [String] = []
            if local { out += ["--stt", Self.localSTT] }
            if Self.languages.contains(where: { $0.code == language && !$0.code.isEmpty }) {
                out += ["--stt-language", language]
            }
            return out
        }

        /// Whether the disclosure may say "your voice stays on this Mac".
        public static func staysLocal(brainReported: Bool?) -> Bool { brainReported == true }
    }

    /// Pick the command: the brain bundled in the app (DMG build), then the
    /// recorded venv Python, then the venv next to the app, then `uv run` in
    /// the repo. `exists` is injected for tests.
    public static func command(install: Install?, bundlePath: String, uvCandidates: [String],
                               host: String, port: Int, providerSpec: String, extraArguments: [String] = [],
                               exists: (String) -> Bool) throws -> Command {
        let serve = ["-m", "swoopdrop.cli", "serve", "--host", host, "--port", String(port), "--provider", providerSpec]
            + extraArguments
        return try pythonCommand(serve, install: install, bundlePath: bundlePath, uvCandidates: uvCandidates,
                                 exists: exists)
    }

    /// The same interpreter search for any `python ARGS` (the updater runs
    /// `-m swoopdrop.cli update ...` with it).
    public static func pythonCommand(_ pythonArguments: [String], install: Install?, bundlePath: String,
                                     uvCandidates: [String], exists: (String) -> Bool) throws -> Command {
        let serve = pythonArguments
        let bundled = bundledPython(bundlePath: bundlePath)
        if exists(bundled) {
            return Command(executable: bundled, arguments: bundledFlags + serve, bundled: true)
        }
        let nearRoot = rootNextTo(bundlePath: bundlePath)
        let roots = [install?.root, nearRoot].compactMap { $0 }.filter { exists($0 + "/pyproject.toml") }
        let pythons = [install?.python] + roots.map { $0 + "/.venv/bin/python" }
        if let py = pythons.compactMap({ $0 }).first(where: exists) {
            return Command(executable: py, arguments: serve)
        }
        if let root = roots.first, let uv = uvCandidates.first(where: exists) {
            return Command(executable: uv, arguments: ["run", "--quiet", "--project", root, "python"] + serve)
        }
        throw LaunchError.notInstalled
    }

    public static let notInstalledMessage =
        "Swoopdrop could not find its brain. In the Swoopdrop folder, run: make app"

    /// Turn the tail of the brain's log into one plain sentence. `bundled`:
    /// the brain shipped inside the app, so the fix is a fresh download, not
    /// `make app`.
    public static func explain(logTail: String, port: Int, bundled: Bool = false) -> String {
        let t = logTail
        if bundled && (t.contains("No module named") || t.contains("ModuleNotFoundError")
            || t.contains("Library not loaded") || t.contains("code signature")) {
            return "Swoopdrop's built-in brain is damaged. Download Swoopdrop again and replace the app."
        }
        if t.contains("No module named") || t.contains("ModuleNotFoundError") {
            return "The brain's Python setup is incomplete. In the Swoopdrop folder, run: make app"
        }
        if t.contains("already in use") || t.contains("Address already in use") || t.contains("Errno 48") {
            return "Port \(port) is taken by another program. Quit it, or change the brain URL in Settings."
        }
        if t.contains("must be private") {
            return "The folder ~/.swoopdrop is shared with other users. Run: chmod 700 ~/.swoopdrop"
        }
        if t.contains("requires a different Python") || t.contains("SyntaxError") {
            return "The brain needs Python 3.11 or newer. Run: make app"
        }
        let last = t.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
        if let last, !last.isEmpty {
            return "The brain stopped: \(last.prefix(160))"
        }
        return "The brain did not start. See ~/Library/Logs/Swoopdrop/brain.log"
    }
}
