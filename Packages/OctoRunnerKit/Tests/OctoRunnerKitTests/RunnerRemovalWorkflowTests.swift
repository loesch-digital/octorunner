import Foundation
@testable import AppShellFeature
import Testing

@MainActor
struct RunnerRemovalWorkflowTests {
    @Test func aJobThatStartedAfterReviewRequiresAnotherConfirmation() async throws {
        let job = RunnerRemovalJob(id: "org/repo#42", repository: "org/repo", workflow: "CI", name: "Build")
        let fixture = RemovalWorkflowFixture(activity: .busy([job]))
        let result = try await fixture.workflow.execute([.service, .github, .files], confirmed: .idle)
        #expect(result == .review(.busy([job])))
        #expect(fixture.events == ["activity"])

        let confirmed = try await fixture.workflow.execute([.service, .github, .files], confirmed: .busy([job]))
        #expect(confirmed == .complete)
        #expect(fixture.events == ["activity", "activity", "service", "github", "files", "list"])
    }

    @Test func onlyTheEnabledActionsRun() async throws {
        let fixture = RemovalWorkflowFixture(activity: .idle)
        #expect(try await fixture.workflow.execute([.github], confirmed: .idle) == .complete)
        #expect(fixture.events == ["activity", "github", "list"])
    }

    @Test func permissionFailurePreservesFilesAndListAndDoesNotRepeatCompletedAction() async throws {
        let fixture = RemovalWorkflowFixture(activity: .idle)
        fixture.failGitHub = true
        let selection: Set<RunnerRemovalAction> = [.service, .github, .files]
        await #expect(throws: RemovalTestError.denied) {
            _ = try await fixture.workflow.execute(selection, confirmed: .idle)
        }
        #expect(fixture.events == ["activity", "service", "github"])
        fixture.failGitHub = false

        #expect(try await fixture.workflow.execute(selection, confirmed: .idle) == .complete)
        #expect(fixture.events == ["activity", "service", "github", "activity", "github", "files", "list"])
    }

    @Test func unknownActivityRequiresExplicitReview() async throws {
        let fixture = RemovalWorkflowFixture(activity: .unknown)
        #expect(try await fixture.workflow.execute([.github], confirmed: .idle) == .review(.unknown))
        #expect(fixture.events == ["activity"])
    }

    @Test func failedPreflightPreventsEveryMutation() async throws {
        let fixture = RemovalWorkflowFixture(activity: .idle)
        let workflow = RunnerRemovalWorkflow(
            activity: { .idle },
            validate: { _ in throw RemovalTestError.denied },
            perform: { action, _ in fixture.events.append(action.rawValue) },
            removeEntry: { fixture.events.append("list") }
        )
        await #expect(throws: RemovalTestError.denied) {
            _ = try await workflow.execute([.github, .files], confirmed: .idle)
        }
        #expect(fixture.events.isEmpty)
    }

    @Test func aJobDetectedJustBeforeStoppingReturnsToReview() async throws {
        let job = RunnerRemovalJob(id: "org/repo#43", repository: "org/repo", workflow: "CI", name: "Test")
        let fixture = RemovalWorkflowFixture(activity: .idle)
        let workflow = RunnerRemovalWorkflow(
            activity: { .idle },
            perform: { _, _ in throw RunnerRemovalNeedsReview(activity: .busy([job])) },
            removeEntry: { fixture.events.append("list") }
        )
        #expect(try await workflow.execute([.service, .github], confirmed: .idle) == .review(.busy([job])))
        #expect(workflow.completed.isEmpty)
        #expect(fixture.events.isEmpty)
    }

    @Test func aDifferentUnidentifiedWorkerNeedsItsOwnConfirmation() async throws {
        let reviewed = RunnerRemovalActivity.busy([], worker: .init(pid: 90, startedAt: .distantPast))
        let replacement = RunnerRemovalActivity.busy([], worker: .init(pid: 91, startedAt: .distantPast))
        let fixture = RemovalWorkflowFixture(activity: replacement)
        #expect(try await fixture.workflow.execute([.service], confirmed: reviewed) == .review(replacement))
        #expect(fixture.events == ["activity"])
    }

    @Test func anUnidentifiedRemoteJobCannotBeInterruptedFromAnOldWarning() async throws {
        let fixture = RemovalWorkflowFixture(activity: .busy([]))
        await #expect(throws: RunnerRemovalError.jobIdentityUnavailable) {
            _ = try await fixture.workflow.execute([.github], confirmed: .busy([]))
        }
        #expect(fixture.events == ["activity"])
    }

    @Test func removingOnlyTheListEntryDoesNotStopOrUnregister() async throws {
        let fixture = RemovalWorkflowFixture(activity: .busy([]))
        #expect(try await fixture.workflow.execute([], confirmed: .idle) == .complete)
        #expect(fixture.events == ["list"])
    }
}

private enum RemovalTestError: Error { case denied }

@MainActor
private final class RemovalWorkflowFixture {
    let activity: RunnerRemovalActivity
    var events: [String] = []
    var failGitHub = false

    init(activity: RunnerRemovalActivity) { self.activity = activity }

    lazy var workflow = RunnerRemovalWorkflow(
        activity: { [unowned self] in events.append("activity"); return activity },
        perform: { [unowned self] action, _ in
            events.append(action.rawValue)
            if action == .github && failGitHub { throw RemovalTestError.denied }
        },
        removeEntry: { [unowned self] in events.append("list") }
    )
}
