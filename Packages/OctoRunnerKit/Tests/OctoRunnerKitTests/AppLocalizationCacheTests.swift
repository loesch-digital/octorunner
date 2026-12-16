@testable import AppShellFeature
import Foundation
import Testing

struct AppLocalizationCacheTests {
    @Test("A lookup is cached per key and locale")
    func lookupsAreCachedPerLocale() {
        let german = Locale(identifier: "de")
        let english = Locale(identifier: "en")
        let key: String.LocalizationValue = "Measure Runner Storage"
        let first = AppLocalization.string(key, locale: german)
        #expect(AppLocalization.isCached(key, locale: german))
        #expect(!AppLocalization.isCached(key, locale: Locale(identifier: "fr_CA")))
        #expect(AppLocalization.string(key, locale: german) == first)
        #expect(AppLocalization.string(key, locale: english) != first)
    }

    @Test("Interpolated keys are cached per argument and stay correct")
    func interpolatedKeys() {
        let locale = Locale(identifier: "en")
        let a = AppLocalization.string("Measure Runner Storage for \("alpha-cache-test")", locale: locale)
        #expect(AppLocalization.isCached("Measure Runner Storage for \("alpha-cache-test")", locale: locale))
        #expect(!AppLocalization.isCached("Measure Runner Storage for \("beta-cache-test")", locale: locale))
        let b = AppLocalization.string("Measure Runner Storage for \("beta-cache-test")", locale: locale)
        #expect(a.contains("alpha-cache-test"))
        #expect(b.contains("beta-cache-test"))
    }

    @Test("The cache stays bounded")
    func cacheIsBounded() {
        let locale = Locale(identifier: "en")
        for index in 0..<(AppLocalization.cacheLimit + 50) {
            _ = AppLocalization.string("Bound test \(index)", locale: locale)
        }
        #expect(AppLocalization.cachedEntryCount <= AppLocalization.cacheLimit)
    }
}
