import Foundation
import SwiftData

@Model
public final class RunnerPoolEntity {
    public var id: UUID = UUID()
    public var name: String = ""

    @Relationship(deleteRule: .nullify, inverse: \RunnerEntity.pool)
    public var runners: [RunnerEntity] = []

    public init(name: String) {
        self.name = name
    }
}
