import Foundation

/// Include imported runners too. They can rule out unique ownership, but never authorize a signal.
public struct LeftoverTarget: Equatable, Sendable {
    public let runner: RunnerProcessTarget
    public let workPath: String
    public let managed: Bool

    public init(runner: RunnerProcessTarget, workPath: String, managed: Bool) {
        self.runner = runner
        self.workPath = workPath
        self.managed = managed
    }
}
