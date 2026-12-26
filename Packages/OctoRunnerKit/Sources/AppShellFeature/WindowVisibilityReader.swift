import AppKit
import SwiftUI

/// SwiftUI keeps the tasks of a hidden or minimized window running. Views read this value to pause their sampling.
struct WindowVisibilityReader: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeNSView(context: Context) -> ObservingView {
        ObservingView { visible in
            if isVisible != visible { isVisible = visible }
        }
    }

    func updateNSView(_ view: ObservingView, context: Context) {}

    final class ObservingView: NSView {
        private let changed: (Bool) -> Void

        init(changed: @escaping (Bool) -> Void) {
            self.changed = changed
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }

        @objc private func occlusionChanged() {
            guard let window else { return }
            changed(window.occlusionState.contains(.visible))
        }
    }
}

extension EnvironmentValues {
    @Entry var isWindowVisible = true
}
