import AppKit
import RunnerEngine

@MainActor
public enum AppQuitConfirmation {
    public static func makeCloseWindowAlert(locale: Locale = .current, keepsMonitoring: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = AppLocalization.string("Close OctoRunner window?", locale: locale)
        alert.informativeText = AppLocalization.string(
            "Closing the window keeps OctoRunner and its runners active.", locale: locale)
        if keepsMonitoring {
            alert.informativeText += "\n\n" + AppLocalization.string(
                "If you quit, local runner monitoring continues in the background.", locale: locale)
        }
        alert.addButton(withTitle: AppLocalization.string("Close Window", locale: locale))
        let quit = alert.addButton(withTitle: AppLocalization.string("Quit OctoRunner", locale: locale))
        quit.keyEquivalent = ""
        alert.addButton(withTitle: AppLocalization.string("Cancel", locale: locale)).keyEquivalent = "\u{1b}"
        let stopServices = NSButton(checkboxWithTitle: AppLocalization.string(
            "Also stop runner services when quitting", locale: locale), target: nil, action: nil)
        stopServices.sizeToFit()
        alert.accessoryView = stopServices
        return alert
    }

    static func confirmStoppingJobs(_ descriptions: [String], locale: Locale) async -> Bool {
        guard !descriptions.isEmpty else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = AppLocalization.string("Interrupt running jobs?", locale: locale)
        alert.informativeText = AppLocalization.string(
            "Stopping these runners will interrupt their current jobs.", locale: locale)
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        text.string = descriptions.joined(separator: "\n\n")
        text.font = .systemFont(ofSize: NSFont.systemFontSize)
        text.isEditable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.maxSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.containerSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        let list = NSScrollView(frame: text.frame)
        list.documentView = text
        list.hasVerticalScroller = true
        list.borderType = .bezelBorder
        alert.accessoryView = list
        alert.addButton(withTitle: AppLocalization.string("Cancel", locale: locale)).keyEquivalent = "\u{1b}"
        let stop = alert.addButton(withTitle: AppLocalization.string("Stop Runners and Quit", locale: locale))
        stop.hasDestructiveAction = true
        stop.keyEquivalent = ""
        var response = NSApplication.ModalResponse.abort
        await present(modal: { response = alert.runModal() })
        return response == .alertSecondButtonReturn
    }

    public static func makeAlert(locale: Locale = .current, keepsMonitoring: Bool = false) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = AppLocalization.string("Confirm quitting OctoRunner", locale: locale)
        alert.informativeText = AppLocalization.string("""
        OctoRunner and its menu bar item will close. Directly managed runners must be idle before OctoRunner can stop them and quit. Installed runner LaunchAgents continue running through launchd.

        Imported runners stay under their existing process manager.
        """, locale: locale)
        if keepsMonitoring {
            alert.informativeText += "\n\n" + AppLocalization.string(
                "Local runner monitoring will continue in the background.", locale: locale)
        }
        alert.addButton(withTitle: AppLocalization.string("Quit OctoRunner", locale: locale))
        alert.addButton(withTitle: AppLocalization.string("Cancel", locale: locale)).keyEquivalent = "\u{1b}"
        return alert
    }

    /// A modal loop inside a main actor task keeps every other main actor task waiting, among
    /// them the runner checks. The run loop starts it outside of the task instead, also while
    /// AppKit waits in its modal mode for the answer to a quit request.
    public static func present(_ makeAlert: @escaping @MainActor () -> NSAlert) async {
        await present(modal: { _ = makeAlert().runModal() })
    }

    static func present(modal: @escaping @MainActor () -> Void) async {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.common, .modalPanel]) {
                MainActor.assumeIsolated { modal() }
                continuation.resume()
            }
        }
    }

    public static func makeBackgroundHandoffError(stoppedRunners: [String] = [], locale: Locale) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = AppLocalization.string("OctoRunner is still open", locale: locale)
        alert.informativeText = AppLocalization.string(
            "The app could not prepare the background service or update. Check the background monitoring setting and try again.",
            locale: locale
        )
        appendStoppedRunners(stoppedRunners, to: alert, locale: locale)
        alert.addButton(withTitle: "OK")
        return alert
    }

    private static func appendStoppedRunners(_ names: [String], to alert: NSAlert, locale: Locale) {
        guard !names.isEmpty else { return }
        alert.informativeText += "\n\n" + AppLocalization.string(
            "These runners were stopped and could not be started again: \(names.formatted(.list(type: .and).locale(locale)))",
            locale: locale)
    }

    public static func shouldTerminate(after response: NSApplication.ModalResponse) -> Bool {
        response == .alertFirstButtonReturn
    }

    public static func makeBlockedAlert(error: any Error, stoppedRunners: [String] = [], locale: Locale) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = AppLocalization.string("OctoRunner is still open", locale: locale)
        alert.informativeText = switch error as? RunnerSupervisionError {
        case .runnerBusy:
            AppLocalization.string("A directly managed runner is processing a job. Try quitting after the job finishes.", locale: locale)
        case .activityUnknown, .operationInProgress:
            AppLocalization.string("OctoRunner is waiting for a runner status. Try quitting again shortly.", locale: locale)
        default:
            AppLocalization.string("A runner could not be stopped. Check its status before quitting again.", locale: locale)
        }
        appendStoppedRunners(stoppedRunners, to: alert, locale: locale)
        alert.addButton(withTitle: "OK")
        return alert
    }
}
