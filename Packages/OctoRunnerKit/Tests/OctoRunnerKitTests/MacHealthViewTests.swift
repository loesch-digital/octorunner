import AppKit
@testable import AppShellFeature
import SwiftUI
import TelemetryKit
import Testing

@MainActor
struct MacHealthViewTests {
    @Test("Health controls are searchable in either language")
    func search() {
        for (language, query) in [
            ("en", "fseventsd limit"), ("de", "fseventsd Grenze"),
            ("en", "automatically end"), ("de", "automatisch beenden")
        ] {
            #expect(SettingsTab.matching(query, locale: Locale(identifier: language)) == [.notifications])
        }
    }

    @Test("Health measurements, warnings and leftover processes fit narrow and wide dashboards")
    func layout() throws {
        let now = Date(timeIntervalSince1970: 10_000)
        let process = InspectedRunnerProcess(
            runner: RunnerProcessTarget(id: UUID(), name: "Test runner", rootPath: "/fixture"),
            metadata: RunnerProcessMetadata(
                identity: ProcessIdentity(pid: 42, startSeconds: 100, startMicroseconds: 1),
                parentPID: 1, userID: 501, executablePath: "/fixture/_work/tool",
                cpuTimeSeconds: nil, residentBytes: 120_000_000
            ),
            cpuPercent: nil, sampledAt: now
        )
        let sample = MacHealthSample(
            sampledAt: now, identity: .init(pid: 21, startSeconds: 30, startMicroseconds: 1),
            footprintBytes: 3_000_000_000,
            swapUsedBytes: 500_000_000, swapTotalBytes: 1_000_000_000
        )
        for language in ["de", "en"] {
            for width in [580.0, 1100.0] {
                var heights: [CGFloat] = []
                for populated in [false, true] {
                    let card = MacHealthCard(
                        latest: populated ? sample : nil, warningActive: populated,
                        leftovers: populated ? [process] : [], scanFailed: !populated,
                        isEnding: false, outcome: populated ? .stillRunning : nil,
                        restartTarget: populated ? sample.identity : nil,
                        restartResult: populated ? .busy : nil,
                        restart: { _ in Issue.record("Rendering must not restart the service") },
                        end: { _ in Issue.record("Rendering must not end a process") }
                    )
                    let host = NSHostingView(rootView: card
                        .environment(\.locale, Locale(identifier: language))
                        .frame(width: width))
                    let size = host.fittingSize
                    #expect(size.width <= width)
                    #expect(size.height > 0)
                    heights.append(size.height)
                    host.setFrameSize(size)
                    host.layoutSubtreeIfNeeded()
                    let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: image)
                    #expect(image.pixelsWide > 0 && image.pixelsHigh > 0)
                }
                #expect(heights[1] > heights[0])
            }
        }
    }
}
