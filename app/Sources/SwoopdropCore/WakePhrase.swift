import Foundation
/// The spoken wake phrase ("Hey Soup" or "Hey Swoopdrop"). Used only on a local,
/// on-device transcript; the text is matched and thrown away, never sent anywhere.
public enum WakePhrase {
    public static func matches(_ text: String) -> Bool {
        let letters = text.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        let t = String(letters)
        let pattern = #"\b(hey|hi)\s+(swoop\s?drop|soup(?!\s+s\b))\b"#
        return t.range(of: pattern, options: .regularExpression) != nil
    }
}
