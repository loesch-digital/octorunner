import Foundation

/// The order of a confirmed quit. Runners that were stopped for it start again whenever a later step fails.
@MainActor
public struct AppQuitSequence {
    public enum Failure: Error {
        /// A runner or its service could not be stopped.
        case blocked(any Error, stoppedRunners: [String])
        /// The background service or the pending update was not ready.
        case handoff(stoppedRunners: [String])
    }

    let stopServices: () async throws -> Void
    let stopDirectRunners: () async throws -> Void
    let handOff: () async throws -> Void
    /// Returns the names of runners that could not be started again.
    let resume: () async -> [String]

    public init(stopServices: @escaping () async throws -> Void, stopDirectRunners: @escaping () async throws -> Void,
                handOff: @escaping () async throws -> Void, resume: @escaping () async -> [String]) {
        self.stopServices = stopServices
        self.stopDirectRunners = stopDirectRunners
        self.handOff = handOff
        self.resume = resume
    }

    public func run() async throws(Failure) {
        do {
            try await stopServices()
            try await stopDirectRunners()
        } catch {
            throw .blocked(error, stoppedRunners: await resume())
        }
        do { try await handOff() }
        catch { throw .handoff(stoppedRunners: await resume()) }
    }
}
