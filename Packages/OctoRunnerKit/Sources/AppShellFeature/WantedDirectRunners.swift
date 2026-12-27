import Foundation

/// The directly managed runners that were running when OctoRunner last ended.
/// Quitting or updating the app stops them, and the next launch starts exactly these again.
struct WantedDirectRunners: @unchecked Sendable {
    private static let key = "wantedDirectRunners"
    // UserDefaults is documented as thread safe. Only the supervisor writes this key.
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var ids: Set<UUID> {
        Set((defaults.stringArray(forKey: Self.key) ?? []).compactMap(UUID.init(uuidString:)))
    }

    func set(_ id: UUID, wanted: Bool) {
        var ids = ids
        guard wanted ? ids.insert(id).inserted : ids.remove(id) != nil else { return }
        defaults.set(ids.map(\.uuidString).sorted(), forKey: Self.key)
    }
}
