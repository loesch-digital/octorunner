import Foundation
import Synchronization

/// Decodes a stored blob on first access and reuses the result. History entries are created for every stored job,
/// but only a few ever show their steps or pull requests.
final class LazyDecodedValue<Value: Sendable>: Sendable {
    private enum State {
        case pending
        case decoded(Value?)
    }

    private let state = Mutex(State.pending)
    private let decodeCounter = Atomic<Int>(0)
    private let decode: @Sendable () -> Value?

    init(_ decode: @escaping @Sendable () -> Value?) { self.decode = decode }

    var value: Value? {
        state.withLock { state in
            if case .decoded(let value) = state { return value }
            decodeCounter.add(1, ordering: .relaxed)
            let value = decode()
            state = .decoded(value)
            return value
        }
    }

    var decodeCount: Int { decodeCounter.load(ordering: .relaxed) }
}
