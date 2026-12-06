import Foundation
import SwiftData

public enum OctoRunnerPersistence {
    public static var schema: Schema {
        Schema([
            RunnerEntity.self,
            RunnerPoolEntity.self,
            JobRunEntity.self,
            GitHubAccountEntity.self,
            AuditLogEntity.self
        ])
    }

    public static var defaultStoreURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support")
        let dir = appSupport.appending(path: "io.octorunner.macos", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let dedicatedStore = dir.appending(path: "octorunner.store")
        let legacyDefaultStore = appSupport.appending(path: "default.store")

        // If the dedicated store doesn't exist yet, copy over any existing v0.2.x default.store so the user's account is preserved
        if !FileManager.default.fileExists(atPath: dedicatedStore.path),
           FileManager.default.fileExists(atPath: legacyDefaultStore.path) {
            try? FileManager.default.copyItem(at: legacyDefaultStore, to: dedicatedStore)
        }
        return dedicatedStore
    }

    public static func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(
            UUID().uuidString,
            schema: schema,
            isStoredInMemoryOnly: true
        )
        return try ModelContainer(for: schema, configurations: [config])
    }

    /// An update startup must fail closed if the existing store cannot open.
    public static func openStoreForUpdate(at url: URL) throws -> ModelContainer {
        guard !isCorruptedSQLiteFile(at: url) else { throw CocoaError(.fileReadCorruptFile) }
        let schema = schema
        return try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
    }

    public static func makeSharedContainer(storeURL: URL? = nil) throws -> ModelContainer {
        try openStoreForUpdate(at: storeURL ?? defaultStoreURL)
    }

    private static func isCorruptedSQLiteFile(at storeURL: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: storeURL.path) else { return false }
        guard let handle = try? FileHandle(forReadingFrom: storeURL) else { return false }
        defer { try? handle.close() }
        guard let headerData = try? handle.read(upToCount: 16), !headerData.isEmpty else {
            return false
        }
        let sqliteMagic = Data("SQLite format 3\0".utf8)
        return headerData != sqliteMagic
    }

}
