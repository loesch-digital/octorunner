import Foundation
import Synchronization

enum AppLocalization {
    static let cacheLimit = 2_000

    private struct CacheKey: Hashable {
        /// `String.LocalizationValue` is not `Hashable`; its description carries the key and all arguments.
        let value: String
        let locale: String
    }

    private static let cache = Mutex<[CacheKey: String]>([:])

    /// Resolves a package string. Results are cached because SwiftUI view bodies call this on every
    /// update, and an uncached lookup re-reads and parses the string table each time.
    static func string(_ key: String.LocalizationValue, locale: Locale) -> String {
        let cacheKey = CacheKey(value: String(describing: key), locale: locale.identifier)
        if let cached = cache.withLock({ $0[cacheKey] }) { return cached }
        let resolved = String(localized: LocalizedStringResource(key, locale: locale, bundle: .atURL(Bundle.module.bundleURL)))
        cache.withLock { entries in
            if entries.count >= cacheLimit { entries.removeAll(keepingCapacity: true) }
            entries[cacheKey] = resolved
        }
        return resolved
    }

    static var cachedEntryCount: Int { cache.withLock { $0.count } }

    static func isCached(_ key: String.LocalizationValue, locale: Locale) -> Bool {
        let cacheKey = CacheKey(value: String(describing: key), locale: locale.identifier)
        return cache.withLock { $0[cacheKey] != nil }
    }
}
