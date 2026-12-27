import AppKit
import CoreModels
import Observation
import RunnerEngine
import SwiftUI

@Observable
@MainActor
public final class AppIntegrationController {
    public private(set) var loginState: LoginItemState = .disabled
    public private(set) var isApplyingLogin = false
    public var errorMessage: String?

    @ObservationIgnored private let preferences: AppPreferencesStore
    @ObservationIgnored private let loginService: any LoginItemServicing
    @ObservationIgnored private var loginOperation = 0
    @ObservationIgnored private var hasPresentedWindow = false

    public init(preferences: AppPreferencesStore, loginService: any LoginItemServicing = SystemLoginItemService()) {
        self.preferences = preferences
        self.loginService = loginService
    }

    public func refreshLoginState() async {
        guard !isApplyingLogin else { return }
        loginOperation += 1
        let operation = loginOperation
        let actual = await loginService.status()
        guard !Task.isCancelled, !isApplyingLogin, operation == loginOperation else { return }
        loginState = actual
        preferences.launchAtLogin = actual == .enabled
    }

    public func setLaunchAtLogin(_ enabled: Bool) async {
        guard !isApplyingLogin else { return }
        loginOperation += 1
        isApplyingLogin = true
        errorMessage = nil
        defer { isApplyingLogin = false }
        do {
            let actual = await loginService.status()
            try Task.checkCancellation()
            if (actual == .enabled) != enabled || (actual == .requiresApproval && !enabled) {
                try await loginService.setEnabled(enabled)
            }
        } catch is CancellationError {
            // Registration may already have reached macOS; always reconcile its actual state.
        } catch {
            errorMessage = error.localizedDescription
        }
        let actual = await loginService.status()
        loginState = actual
        preferences.launchAtLogin = actual == .enabled
    }

    public static func shouldShowDock(hasVisibleDashboard: Bool, showInMenuBar: Bool, hideDockWhenClosed: Bool) -> Bool {
        hasVisibleDashboard || !showInMenuBar || !hideDockWhenClosed
    }

    func desiredDockPolicy(hasVisibleDashboard: Bool, hasMinimizedWindow: Bool = false) -> NSApplication.ActivationPolicy {
        let hasOpenWindow = hasVisibleDashboard || hasMinimizedWindow
        hasPresentedWindow = hasPresentedWindow || hasOpenWindow
        // Before SwiftUI presents its first window, "no visible window" means
        // startup, not a user closing the dashboard. Demoting here can prevent
        // Launch Services/XCTest from ever completing foreground activation.
        guard hasPresentedWindow else { return .regular }
        let show = Self.shouldShowDock(
            hasVisibleDashboard: hasOpenWindow,
            showInMenuBar: preferences.showInMenuBar,
            hideDockWhenClosed: preferences.hideDockIconWhenClosed
        )
        return show ? .regular : .accessory
    }

    public func backgroundDockMenu(hasVisibleWindow: Bool, hasMinimizedWindow: Bool = false, locale: Locale) -> NSMenu? {
        let dockPolicy = desiredDockPolicy(hasVisibleDashboard: hasVisibleWindow, hasMinimizedWindow: hasMinimizedWindow)
        guard hasPresentedWindow, !hasVisibleWindow, !hasMinimizedWindow, dockPolicy == .regular else { return nil }

        let menu = NSMenu()
        menu.autoenablesItems = false
        let status = NSMenuItem(
            title: AppLocalization.string("Monitoring is running in the background", locale: locale),
            action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        return menu
    }

    public func applyDockVisibility(hasVisibleDashboard: Bool, hasMinimizedWindow: Bool = false) {
        let policy = desiredDockPolicy(hasVisibleDashboard: hasVisibleDashboard, hasMinimizedWindow: hasMinimizedWindow)
        if NSApplication.shared.activationPolicy() != policy {
            NSApplication.shared.setActivationPolicy(policy)
        }
    }
}
