import CoreModels
import Foundation

enum RunnerRemovalAudit {
    static func removedEntry(name: String, id: UUID, actorLogin: String?) -> AuditLogEntity {
        AuditLogEntity(category: .runnerLifecycle, severity: .warning, title: "Runner Removed",
            summary: "Removed runner \(name) (\(id.uuidString)) from OctoRunner",
            actorAccountLogin: actorLogin, targetRunnerName: name)
    }
}
