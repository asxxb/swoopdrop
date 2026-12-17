import Foundation
import Testing
@testable import SwoopdropCore

@Suite struct AgyCLITests {
    @Test func installedPathsFindsEveryExecutableCandidateInOrder() {
        let existing: Set<String> = ["/Users/test/.local/bin/agy", "/opt/homebrew/bin/agy"]
        let paths = AgyCLI.installedPaths(home: "/Users/test", isExecutable: { existing.contains($0) })
        #expect(paths == ["/Users/test/.local/bin/agy", "/opt/homebrew/bin/agy"])
        #expect(AgyCLI.find(home: "/Users/test", isExecutable: { existing.contains($0) }) == "/Users/test/.local/bin/agy")
    }

    @Test func removeInstalledBinariesRemovesPresentPathsAndReportsErrors() {
        var existing: Set<String> = ["/Users/test/.local/bin/agy", "/usr/local/bin/agy"]
        struct RemoveErr: LocalizedError {
            var errorDescription: String? { "Permission denied" }
        }
        let failures = AgyCLI.removeInstalledBinaries(
            home: "/Users/test",
            isExecutable: { existing.contains($0) },
            removeItem: { path in
                if path == "/usr/local/bin/agy" { throw RemoveErr() }
                existing.remove(path)
            }
        )
        #expect(!existing.contains("/Users/test/.local/bin/agy"))
        #expect(failures.count == 1)
        #expect(failures[0].path == "/usr/local/bin/agy")
        #expect(failures[0].error == "Permission denied")
    }
}
