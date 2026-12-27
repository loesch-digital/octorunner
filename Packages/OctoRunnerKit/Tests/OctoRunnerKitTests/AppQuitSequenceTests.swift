@testable import AppShellFeature
import AppKit
import Foundation
import RunnerEngine
import Testing

@MainActor
struct AppQuitSequenceTests {
    private final class Steps { var performed: [String] = [] }

    @Test("Every failed step starts the stopped runners again and names those that stay stopped",
          arguments: ["services", "direct", "handoff", "none"])
    func failure(at failing: String) async {
        let steps = Steps()
        func step(_ name: String) throws {
            steps.performed.append(name)
            if name == failing { throw RunnerSupervisionError.runnerBusy }
        }
        let sequence = AppQuitSequence(stopServices: { try step("services") }, stopDirectRunners: { try step("direct") },
            handOff: { try step("handoff") }, resume: { steps.performed.append("resume"); return ["Mac 1"] })
        let order = ["services", "direct", "handoff"]
        do {
            try await sequence.run()
            #expect(failing == "none" && steps.performed == order)
        } catch {
            #expect(steps.performed == order.prefix { $0 != failing } + [failing, "resume"])
            switch error {
            case .blocked(let cause, let stopped):
                #expect(failing != "handoff" && stopped == ["Mac 1"])
                #expect(cause as? RunnerSupervisionError == .runnerBusy)
                let alert = AppQuitConfirmation.makeBlockedAlert(error: cause, stoppedRunners: stopped, locale: Locale(identifier: "de"))
                #expect(alert.informativeText.contains("nicht wieder gestartet werden: Mac 1"))
            case .handoff(let stopped):
                #expect(failing == "handoff" && stopped == ["Mac 1"])
            }
        }
    }

    @Test("Other main actor work goes on while an alert is open", .timeLimit(.minutes(1)))
    func alertDoesNotBlock() async {
        var progressed = false
        await AppQuitConfirmation.present(modal: {
            Task { @MainActor in progressed = true }
            let deadline = Date().addingTimeInterval(10)
            while !progressed, Date() < deadline { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        })
        #expect(progressed)
    }

    @Test("The list of wanted runners keeps only runners that should run")
    func wantedList() throws {
        let wanted = WantedDirectRunners(defaults: try TestDefaults.make())
        let first = UUID(), second = UUID()
        wanted.set(first, wanted: true)
        wanted.set(second, wanted: true)
        wanted.set(first, wanted: false)
        #expect(wanted.ids == [second])
    }
}
