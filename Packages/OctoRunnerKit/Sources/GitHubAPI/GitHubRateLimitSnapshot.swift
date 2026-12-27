import Foundation

public struct GitHubRateLimitSnapshot: Sendable, Equatable {
    public let limit: Int?
    public let remaining: Int?
    public let resetAt: Date?
    public let retryAfterSeconds: TimeInterval?
    public let observedAt: Date

    public init(headers: [String: String], observedAt: Date = .now) {
        func nonnegative(_ value: String?) -> Int? {
            guard let value, let number = Int(value), number >= 0 else { return nil }
            return number
        }
        limit = nonnegative(headers["x-ratelimit-limit"])
        remaining = nonnegative(headers["x-ratelimit-remaining"])
        resetAt = nonnegative(headers["x-ratelimit-reset"]).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        retryAfterSeconds = nonnegative(headers["retry-after"]).map(TimeInterval.init)
        self.observedAt = observedAt
    }

    /// GitHub can report its secondary limit only in the message and asks for at least one minute of waiting then.
    public init(response: GitHubActionsHTTPResponse, observedAt: Date = .now) {
        var headers = response.headers
        if [403, 429].contains(response.statusCode), headers["retry-after"] == nil, headers["x-ratelimit-remaining"] != "0",
           response.data.count <= 16 * 1024,
           let error = try? JSONDecoder().decode(Message.self, from: response.data),
           error.message.localizedCaseInsensitiveContains("secondary rate limit") {
            headers["retry-after"] = "60"
        }
        self.init(headers: headers, observedAt: observedAt)
    }

    private struct Message: Decodable { let message: String }
}
