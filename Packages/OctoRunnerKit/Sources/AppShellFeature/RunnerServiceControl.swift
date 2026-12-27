import RunnerEngine

/// Stops or restarts the background service of an idle runner. A running job is never interrupted here.
@MainActor
struct RunnerServiceControl {
    /// The service has stopped, but it could not be loaded again.
    struct StartFailed: Error {}

    let review: () async throws -> RunnerRemovalActivity?
    let stop: (RunnerRemovalActivity) async throws -> Void
    let load: () async throws -> Void
    var wait: () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }

    func stopWhenIdle() async throws {
        do {
            guard let reviewed = try await review() else { return }
            guard reviewed == .idle else { throw RunnerSupervisionError.runnerBusy }
            try await stop(reviewed)
        } catch is RunnerRemovalNeedsReview {
            throw RunnerSupervisionError.runnerBusy
        } catch RunnerRemovalError.jobIdentityUnavailable {
            throw RunnerSupervisionError.runnerBusy
        }
    }

    /// Runs to its end once accepted: a closed dialog must not leave the service stopped.
    func restartWhenIdle() async throws {
        try await Task { try await stopAndLoad() }.value
    }

    private func stopAndLoad() async throws {
        try await stopWhenIdle()
        // After launchd has let the service go, its processes can need a moment to end.
        for _ in 0..<15 {
            do { return try await load() }
            catch RunnerSupervisionError.operationInProgress { try? await wait() }
            catch { throw StartFailed() }
        }
        throw StartFailed()
    }
}
