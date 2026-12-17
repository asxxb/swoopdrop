import Foundation

/// Where the Antigravity CLI (`agy`) lives and how to install it.
public enum AgyCLI {
    /// Provider spec handed to the brain; "default" means no --model flag.
    public static let spec = "agy:default"

    public static let installCommand = "curl -fsSL https://antigravity.google/cli/install.sh | bash"

    /// The installer puts the binary in ~/.local/bin; Homebrew paths are the fallbacks.
    public static func candidates(home: String) -> [String] {
        ["\(home)/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
    }

    /// First candidate that is an executable file, or nil when agy is not installed.
    public static func find(
        home: String = NSHomeDirectory(),
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        candidates(home: home).first(where: isExecutable)
    }
}
