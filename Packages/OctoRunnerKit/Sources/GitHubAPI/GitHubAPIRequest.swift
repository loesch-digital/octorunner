import Foundation

extension URLRequest {
    /// A request to the GitHub REST API. All clients use the same API version.
    public init(gitHubAPI url: URL, token: String? = nil, method: String = "GET", timeout: TimeInterval = 15) {
        self.init(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        httpMethod = method
        httpShouldHandleCookies = false
        if let token { setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
    }
}
