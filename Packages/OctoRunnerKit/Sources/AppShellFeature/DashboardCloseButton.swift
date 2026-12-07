import AppKit
import SwiftUI

/// Intercepts the dashboard traffic light while preserving the original AppKit close action.
public struct DashboardCloseButton: NSViewRepresentable {
    private let shouldClose: @MainActor (NSWindow) -> Bool

    public init(shouldClose: @escaping @MainActor (NSWindow) -> Bool) {
        self.shouldClose = shouldClose
    }

    public func makeNSView(context: Context) -> ButtonBinding {
        ButtonBinding(shouldClose: shouldClose)
    }

    public func updateNSView(_ view: ButtonBinding, context: Context) {
        view.shouldClose = shouldClose
        view.bindCloseButton()
    }

    public static func dismantleNSView(_ view: ButtonBinding, coordinator: ()) {
        view.restoreCloseButton()
    }

    public final class ButtonBinding: NSView {
        var shouldClose: @MainActor (NSWindow) -> Bool
        private weak var closeButton: NSButton?
        private weak var originalTarget: AnyObject?
        private var originalAction: Selector?

        init(shouldClose: @escaping @MainActor (NSWindow) -> Bool) {
            self.shouldClose = shouldClose
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            bindCloseButton()
        }

        func bindCloseButton() {
            let button = window?.standardWindowButton(.closeButton)
            guard closeButton !== button || button?.target !== self else { return }
            restoreCloseButton()
            guard let button, let action = button.action else { return }
            originalTarget = button.target
            originalAction = action
            closeButton = button
            button.target = self
            button.action = #selector(closeRequested(_:))
        }

        func restoreCloseButton() {
            if let closeButton, closeButton.target === self {
                closeButton.target = originalTarget
                closeButton.action = originalAction
            }
            closeButton = nil
        }

        @objc private func closeRequested(_ sender: NSButton) {
            guard let window, shouldClose(window), let originalAction else { return }
            NSApplication.shared.sendAction(originalAction, to: originalTarget, from: sender)
        }
    }
}
