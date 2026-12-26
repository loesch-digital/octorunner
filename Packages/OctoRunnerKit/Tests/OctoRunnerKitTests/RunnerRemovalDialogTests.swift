import AppKit
@testable import AppShellFeature
import SwiftUI
import Testing

@MainActor
struct RunnerRemovalDialogTests {
    @Test("An unknown activity asks for a new check instead of offering a step that must fail")
    func unknownActivity() {
        #expect(RunnerRemovalDialog.needsNewCheck(activity: .unknown, pending: [.service]))
        #expect(RunnerRemovalDialog.needsNewCheck(activity: .unknown, pending: [.github, .files]))
        #expect(!RunnerRemovalDialog.needsNewCheck(activity: .unknown, pending: []))
        #expect(!RunnerRemovalDialog.needsNewCheck(activity: .busy([]), pending: [.service]))
        #expect(!RunnerRemovalDialog.needsNewCheck(activity: .idle, pending: [.service]))
    }

    @Test func rendersBusyRunnerInGerman() throws {
        let job = RunnerRemovalJob(id: "orlet#42", repository: "loesch-digital/orlet-ios-app", workflow: "CI", name: "Build & Unit-Tests")
        let view = RunnerRemovalDialog(
            name: "orlet-macbook-pro-frank-1", scope: "loesch-digital/orlet-ios-app",
            paths: .init(root: "/Users/frank/Library/Application Support/io.octorunner.macos/runners/orlet-macbook-pro-frank-1",
                work: "/Users/frank/Library/OctoRunnerWorkspaces/9168c5a2638820f3490c03e299279cb46f6c02ac6ee982e766d99e75c722ced3",
                rootBytes: 146_000_000, workBytes: 3_120_000_000),
            available: [.service, .github, .files], selection: [.service, .github],
            activity: .busy([job]), loading: false, applying: false, completed: [], failure: nil,
            toggle: { _, _ in }, cancel: {}, confirm: {}
        )
        .environment(\.locale, Locale(identifier: "de_DE"))
        .environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: view)
        let bounds = CGRect(x: 0, y: 0, width: 520, height: host.fittingSize.height)
        #expect(bounds.height > 300)
        #expect(bounds.height < 630)
        guard let output = ProcessInfo.processInfo.environment["OCTORUNNER_REMOVAL_SCREENSHOT"] else { return }
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        host.frame = bounds
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: bounds))
        host.cacheDisplay(in: bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(filePath: output), options: .atomic)
    }
}
