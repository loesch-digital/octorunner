import Foundation

/// URLSession never follows a redirect on its own: it would not check where the authorization goes.
public final class GitHubActionsRedirectDelegate: NSObject, URLSessionTaskDelegate {
    public func urlSession(_ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }

    /// GitHub answers reads of a renamed or transferred repository with its new API address. Repeats such a
    /// read there with the same headers. Changes are not repeated, and the token stays on api.github.com.
    static func followUp(to response: GitHubActionsHTTPResponse, for request: URLRequest) -> URLRequest? {
        guard [301, 302, 307, 308].contains(response.statusCode), request.httpMethod == "GET",
              request.url?.host == "api.github.com",
              let location = response.headers["location"], let target = URLComponents(string: location),
              target.scheme == "https", target.host == "api.github.com", target.port == nil || target.port == 443,
              target.user == nil, target.password == nil, target.fragment == nil, let url = target.url else { return nil }
        var next = request
        next.url = url
        return next
    }
}
