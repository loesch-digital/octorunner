import CoreModels
import Foundation

public enum MonitoringStorage {
    public static var directory: URL {
        AppIdentity.supportDirectory.appending(path: "background-monitoring", directoryHint: .isDirectory)
    }
}
