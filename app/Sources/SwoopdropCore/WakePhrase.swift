import Foundation
/// The spoken wake phrase. Used only on a local, on-device transcript; the text is matched
/// and thrown away, never sent anywhere.
///  - The Swoopdrop family (swoopdrop, soopdrop, woupdrop, soup drop ...) wakes anywhere.
///  - "soup" wakes only as the first word or right after "hey"/"hi", and never as "soup's".
public enum WakePhrase {
    public static func matches(_ text: String) -> Bool {
        let words = normalizedWords(text)
        guard !words.isEmpty else { return false }
        return nameFamily(words) || soup(words)
    }

    static func normalizedWords(_ text: String) -> [String] {
        let letters = text.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(letters).split(separator: " ").map(String.init)
    }

    private static let name = Array("swoopdrop")

    private static func nameFamily(_ words: [String]) -> Bool {
        for i in words.indices {
            if close(words[i]) { return true }
            if i + 1 < words.count, close(words[i] + words[i + 1]) { return true }
        }
        return false
    }

    private static func close(_ candidate: String) -> Bool {
        let c = Array(candidate)
        guard c.count >= 7, c.count <= 11 else { return false }
        return distance(c, name) <= 2
    }

    private static func soup(_ words: [String]) -> Bool {
        func isSoup(_ i: Int) -> Bool {
            guard i < words.count, words[i] == "soup" else { return false }
            return !(i + 1 < words.count && words[i + 1] == "s")
        }
        if isSoup(0) { return true }
        for i in words.indices where words[i] == "hey" || words[i] == "hi" {
            if isSoup(i + 1) { return true }
        }
        return false
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var row = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                row[j] = min(prev[j] + 1, row[j - 1] + 1, prev[j - 1] + cost)
            }
            prev = row
        }
        return prev[b.count]
    }
}
