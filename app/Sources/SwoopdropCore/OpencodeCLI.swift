import Foundation

/// Where OpenCode (`opencode`) lives. Its free models need no sign-in.
public enum OpencodeCLI {
    /// Provider spec handed to the brain; "default" picks the image-capable free model.
    public static let spec = "opencode:default"

    public static func candidates(home: String) -> [String] {
        ["\(home)/.opencode/bin/opencode", "\(home)/.local/bin/opencode",
         "/opt/homebrew/bin/opencode", "/usr/local/bin/opencode"]
    }

    public static func find(
        home: String = NSHomeDirectory(),
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        candidates(home: home).first(where: isExecutable)
    }
}
