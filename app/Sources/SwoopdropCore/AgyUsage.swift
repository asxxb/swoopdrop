import Foundation

/// One quota line from `agy -p "/usage"`, e.g.
/// "Gemini Models  Weekly Limit Remaining  31%  2026-12-23 23:02 +03".
public struct AgyQuota: Equatable {
    public let name: String
    public let remainingPercent: Int
    public let resetsAt: Date?

    public init(name: String, remainingPercent: Int, resetsAt: Date?) {
        self.name = name
        self.remainingPercent = remainingPercent
        self.resetsAt = resetsAt
    }
}

public enum AgyUsage {
    /// Reads every "<name> Weekly Limit Remaining <N>% <reset>" line; other lines are ignored.
    public static func parse(_ text: String) -> [AgyQuota] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm x"
        var out: [AgyQuota] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            guard let marker = line.range(of: "Weekly Limit Remaining") else { continue }
            let name = line[..<marker.lowerBound].trimmingCharacters(in: .whitespaces)
            let rest = line[marker.upperBound...].trimmingCharacters(in: .whitespaces)
            guard let pct = rest.firstIndex(of: "%"), let n = Int(rest[..<pct].trimmingCharacters(in: .whitespaces))
            else { continue }
            let reset = rest[rest.index(after: pct)...].trimmingCharacters(in: .whitespaces)
            out.append(AgyQuota(name: name.isEmpty ? "Quota" : name,
                                remainingPercent: min(100, max(0, n)),
                                resetsAt: formatter.date(from: reset)))
        }
        return out
    }
}
