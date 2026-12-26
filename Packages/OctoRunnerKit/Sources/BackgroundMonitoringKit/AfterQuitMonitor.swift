import Foundation

/// Observes the runners after the app has quit, until the app removes or replaces the configuration.
public struct AfterQuitMonitor: Sendable {
    private let directory: URL
    private let interval: Duration
    private let refresh: @Sendable (UUID) async throws -> Void

    public init(directory: URL) {
        let monitor = LocalBackgroundMonitor(store: MonitoringSnapshotStore(directory: directory))
        self.init(directory: directory, interval: .seconds(15)) { try await monitor.refresh(requiringRevision: $0) }
    }

    init(directory: URL, interval: Duration, refresh: @escaping @Sendable (UUID) async throws -> Void) {
        self.directory = directory
        self.interval = interval
        self.refresh = refresh
    }

    /// A failed check, for example on a full disk, is reported and repeated. Nothing restarts this process if it ends.
    public func run(revision: UUID, failed: @Sendable (any Error) -> Void) async {
        let store = MonitoringSnapshotStore(directory: directory)
        let wakeUps = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let watch = watchDirectory { wakeUps.continuation.yield(()) }
        // Without file events, look often enough for an app that waits about three seconds for this process.
        let pause = watch == nil ? min(interval, .seconds(2)) : interval
        let timer = Task {
            while !Task.isCancelled {
                wakeUps.continuation.yield(())
                do { try await Task.sleep(for: pause) } catch { break }
            }
            wakeUps.continuation.finish()
        }
        defer {
            timer.cancel()
            watch?.cancel()
        }
        await withTaskCancellationHandler {
            var nextRefresh = ContinuousClock.now
            for await _ in wakeUps.stream {
                do {
                    guard try store.readConfiguration()?.revision == revision else { return }
                    guard ContinuousClock.now >= nextRefresh else { continue }
                    // The next timer wake-up must not fall just short of the interval.
                    nextRefresh = .now + interval * 0.9
                    try await refresh(revision)
                } catch is CancellationError {
                    return
                } catch {
                    failed(error)
                }
            }
        } onCancel: {
            timer.cancel()
        }
    }

    private func watchDirectory(_ changed: @escaping @Sendable () -> Void) -> (any DispatchSourceFileSystemObject)? {
        let descriptor = open(directory.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .delete, .rename],
            queue: .global(qos: .utility))
        source.setEventHandler(handler: changed)
        source.setCancelHandler { close(descriptor) }
        source.activate()
        return source
    }
}
