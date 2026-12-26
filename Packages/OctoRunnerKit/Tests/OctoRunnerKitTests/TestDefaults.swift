import Foundation
import Testing

/// Preferences that exist only for one test and never belong to an installed app.
enum TestDefaults {
    static func make() throws -> UserDefaults {
        let name = "octorunner-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}
