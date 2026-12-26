import Foundation
import GitHubAPI

/// Answers each request through a closure and remembers what was asked.
actor CountingTransport: GitHubActionsTransport {
    private(set) var paths: [String] = []
    private let respond: @Sendable (URLRequest) -> GitHubActionsHTTPResponse

    init(_ respond: @escaping @Sendable (URLRequest) -> GitHubActionsHTTPResponse) { self.respond = respond }

    func send(_ request: URLRequest) async throws -> GitHubActionsHTTPResponse {
        paths.append(request.url.map { $0.path + ($0.query.map { "?" + $0 } ?? "") } ?? "")
        return respond(request)
    }
}

extension GitHubActionsHTTPResponse {
    static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Self {
        .init(statusCode: status, headers: headers, data: Data(text.utf8))
    }
}
