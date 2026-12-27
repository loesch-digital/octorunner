@testable import AppShellFeature
import RunnerEngine
import Testing

@MainActor
struct RunnerServiceControlTests {
    private final class Steps { var performed: [String] = [] }

    private func control(_ steps: Steps, activity: RunnerRemovalActivity?, stopError: (any Error)? = nil,
                         loadErrors: [any Error] = []) -> RunnerServiceControl {
        var remaining = loadErrors
        return RunnerServiceControl(review: { activity }, stop: { _ in
            if let stopError { throw stopError }
            steps.performed.append("stop")
        }, load: {
            if !remaining.isEmpty { throw remaining.removeFirst() }
            steps.performed.append("load")
        }, wait: { steps.performed.append("wait") })
    }

    @Test("An idle service stops, and one that is not loaded needs no stop")
    func stops() async throws {
        let steps = Steps()
        try await control(steps, activity: .idle).stopWhenIdle()
        #expect(steps.performed == ["stop"])
        try await control(steps, activity: nil).stopWhenIdle()
        #expect(steps.performed == ["stop"])
    }

    @Test("A running or unknown job is never interrupted, also not by a restart", arguments: [
        RunnerRemovalActivity.busy([]), .busy([.init(id: "1", repository: "a/b", workflow: "CI", name: "Build")]), .unknown
    ])
    func protectsJobs(activity: RunnerRemovalActivity) async {
        let steps = Steps()
        await #expect(throws: RunnerSupervisionError.runnerBusy) { try await control(steps, activity: activity).stopWhenIdle() }
        await #expect(throws: RunnerSupervisionError.runnerBusy) { try await control(steps, activity: activity).restartWhenIdle() }
        #expect(steps.performed.isEmpty)
    }

    @Test("A job that starts between the check and the stop keeps its runner")
    func lateJob() async {
        for error in [RunnerRemovalNeedsReview(activity: .busy([])), RunnerRemovalError.jobIdentityUnavailable] as [any Error] {
            let steps = Steps()
            await #expect(throws: RunnerSupervisionError.runnerBusy) {
                try await control(steps, activity: .idle, stopError: error).restartWhenIdle()
            }
            #expect(steps.performed.isEmpty)
        }
    }

    @Test("A restart finishes although its dialog was closed while the service was ending")
    func restartSurvivesCancellation() async throws {
        let steps = Steps()
        let control = RunnerServiceControl(review: { .idle }, stop: { _ in
            steps.performed.append("stop")
        }, load: {
            try Task.checkCancellation()
            steps.performed.append("load")
        })
        let restart = Task { try await control.restartWhenIdle() }
        restart.cancel()
        try? await restart.value
        #expect(steps.performed == ["stop", "load"])
    }

    @Test("A restart waits for the old process and reports a service that stays stopped")
    func restarts() async throws {
        let steps = Steps()
        let ending = RunnerSupervisionError.operationInProgress
        try await control(steps, activity: .idle, loadErrors: [ending, ending]).restartWhenIdle()
        #expect(steps.performed == ["stop", "wait", "wait", "load"])
        await #expect(throws: RunnerServiceControl.StartFailed.self) {
            try await control(Steps(), activity: .idle, loadErrors: [RunnerSupervisionError.notManaged]).restartWhenIdle()
        }
        await #expect(throws: RunnerServiceControl.StartFailed.self) {
            try await control(Steps(), activity: .idle, loadErrors: Array(repeating: ending, count: 20)).restartWhenIdle()
        }
    }
}
