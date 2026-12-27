import Foundation

/// The names under which the app keeps its data on this Mac. Debug and test builds
/// use their own, so they never open the store, preferences, Keychain items, runner
/// folders or services of an installed release. Preferences follow the bundle ID,
/// which `project.yml` sets to the same value.
public enum AppIdentity {
    #if DEBUG
    public static let identifier = "io.octorunner.macos.debug"
    public static let serviceLabelPrefix = "io.octorunner.debug.agent."
    public static let workspacesDirectoryName = "OctoRunnerWorkspaces-Debug"
    #else
    public static let identifier = "io.octorunner.macos"
    public static let serviceLabelPrefix = "io.octorunner.agent."
    public static let workspacesDirectoryName = "OctoRunnerWorkspaces"
    #endif

    /// Relative to the home folder.
    public static let managedRunnersPath = "Library/Application Support/\(identifier)/runners"

    public static var supportDirectory: URL {
        URL.applicationSupportDirectory.appending(path: identifier, directoryHint: .isDirectory)
    }

    public static var managedRunnersDirectory: URL {
        supportDirectory.appending(path: "runners", directoryHint: .isDirectory)
    }
}
