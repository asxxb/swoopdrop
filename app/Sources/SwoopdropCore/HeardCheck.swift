import Foundation

/// Speech recognition mangles email addresses ("urgent gmail.com"). A transcript that
/// looks like it contains one should be shown to the user before the brain types it.
public enum HeardCheck {
    public static func looksLikeAddress(_ text: String) -> Bool {
        let t = text.lowercased()
        if t.contains("@") { return true }
        let markers = ["gmail", "outlook", "yahoo", "hotmail", "icloud", "dot com", "dot org", "dot net"]
        return markers.contains { t.contains($0) }
    }
}
