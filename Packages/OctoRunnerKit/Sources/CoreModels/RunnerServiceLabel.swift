import Foundation

public enum RunnerServiceLabel {
    public static func forRunner(named name: String) -> String {
        AppIdentity.serviceLabelPrefix + name.lowercased().replacingOccurrences(of: " ", with: "-")
    }
}
