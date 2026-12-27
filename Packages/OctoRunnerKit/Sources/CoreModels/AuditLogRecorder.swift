import Foundation
import OSLog
import SwiftData

@MainActor
public enum AuditLogRecorder {
    private static let logger = Logger(subsystem: "io.octorunner.macos", category: "AuditLog")

    @discardableResult
    public static func record(
        in modelContext: ModelContext,
        category: AuditEventCategory,
        severity: AuditEventSeverity = .info,
        title: String,
        summary: String,
        actorAccountLogin: String? = nil,
        targetRunnerName: String? = nil,
        previousValue: String? = nil,
        newValue: String? = nil
    ) -> AuditLogEntity {
        let entry = AuditLogEntity(
            category: category,
            severity: severity,
            title: title,
            summary: summary,
            actorAccountLogin: actorAccountLogin,
            targetRunnerName: targetRunnerName,
            previousValue: previousValue,
            newValue: newValue
        )
        modelContext.insert(entry)
        do { try modelContext.save() }
        catch { logger.error("An audit entry could not be saved: \(error.localizedDescription, privacy: .private)") }
        return entry
    }
}
