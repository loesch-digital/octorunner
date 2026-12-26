public enum RunnerSupervisionError: Error, Equatable, Sendable {
    case notManaged
    /// A process of another owner, such as an earlier app session or a LaunchAgent, runs this folder.
    case alreadyRunning
    case runnerBusy
    case activityUnknown
    case operationInProgress
    case invalidConfiguration
}
