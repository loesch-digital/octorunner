import AppKit
@testable import AppShellFeature
import SwiftUI
import Testing

@MainActor
struct DashboardStatusBannerTests {
    private static let message = "Update check failed: GitHub did not return the latest release. Try again later."

    /// A split view asks for the smallest size of its columns. A text that insists on its full height then counts as
    /// one letter per line, and the whole window content grows beyond the window.
    @Test("A long message leaves the main window as tall as a short one")
    func fitsWindow() async throws {
        let short = try await contentHeight(message: "OK")
        #expect(short > 0)
        #expect(try await contentHeight(message: Self.message) == short)
    }

    private func contentHeight(message: String) async throws -> CGFloat {
        let size = CGSize(width: 960, height: 680)
        let measured = Box()
        let host = NSHostingView(rootView: NavigationSplitView {
            List { Text(verbatim: "Sidebar") }.navigationSplitViewColumnWidth(min: 220, ideal: 245, max: 285)
        } detail: {
            VStack(spacing: 0) {
                DashboardStatusBanner(message: message, isError: true) {}.padding([.top, .horizontal], 20)
                ScrollView { Text(verbatim: "Content") }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured.height = $0 }
        }.frame(minWidth: 960, minHeight: 620))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        window.setContentSize(size)
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        return measured.height
    }

    @Test("A long message uses the width it has and keeps the banner small", arguments: [40.0, 400, 700])
    func height(width: CGFloat) {
        let long = String(repeating: Self.message + " ", count: 6)
        let banner = DashboardStatusBanner(message: long, isError: true) {}
        let height = NSHostingController(rootView: banner).sizeThatFits(in: CGSize(width: width, height: 10)).height
        #expect(height <= 80, "\(height)")
    }

    private final class Box { var height: CGFloat = 0 }
}
