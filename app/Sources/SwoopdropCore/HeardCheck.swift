import Foundation

/// Speech recognition mangles email addresses ("urgent gmail.com"). A transcript that
/// looks like it contains one should be shown to the user before the brain types it.
public enum HeardCheck {
    public static func looksLikeAddress(_ text: String) -> Bool {
        let t = text.lowercased()
        if t.contains("@") { return true }
        let pattern = #"(gmail|outlook|yahoo|hotmail|icloud)\s*(\.|dot)\s*com|\bdot\s+(com|org|net)\b|\b[a-z0-9-]+\.(com|org|net)\b"#
        return t.range(of: pattern, options: .regularExpression) != nil
    }
}
