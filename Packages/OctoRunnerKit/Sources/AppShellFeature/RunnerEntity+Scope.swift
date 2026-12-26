import CoreModels

extension RunnerEntity {
    /// The repository or organization without the address that all of them share.
    var scopeDisplayName: String { scopeUrlString.replacingOccurrences(of: "https://github.com/", with: "") }
}
