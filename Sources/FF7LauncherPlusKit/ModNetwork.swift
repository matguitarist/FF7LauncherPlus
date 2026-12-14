import Foundation

/// How the app talks to the web for mods: one generic identity, no cookies kept on disk, nothing about the player, the Mac or the library.
public enum ModNetwork {
    /// The app's name and version only.
    public static func userAgent(version: String?) -> String {
        guard let version, !version.isEmpty else { return "FF7LauncherPlus" }
        return "FF7LauncherPlus/\(version)"
    }

    /// The version of the running app, or nil in a test.
    public static var appVersion: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }

    public static func session(timeout: TimeInterval = 30) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.httpAdditionalHeaders = ["Accept-Language": "en", "User-Agent": userAgent(version: appVersion)]
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    /// Only http and https addresses are ever opened or fetched.
    public static func isWeb(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "https" || scheme == "http") && url.host?.isEmpty == false
    }

    public static func isSecure(_ url: URL) -> Bool { url.scheme?.lowercased() == "https" }

    /// A GET request with the app's identity.
    public static func request(_ url: URL, headers: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(userAgent(version: appVersion), forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    /// The body of a reply, never more than `limit` bytes. Throws `URLError(.dataLengthExceedsMaximum)` past it.
    public static func body(_ request: URLRequest, session: URLSession, limit: Int) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request, delegate: SchemeGuard())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.expectedContentLength > Int64(limit) { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit { throw URLError(.dataLengthExceedsMaximum) }
        }
        if http.expectedContentLength >= 0, http.statusCode == 200, Int64(data.count) < http.expectedContentLength { throw URLError(.networkConnectionLost) }
        return (data, http)
    }
}

/// Follows a redirect only to http or https.
final class SchemeGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, ModNetwork.isWeb(url) else { completionHandler(nil); return }
        completionHandler(request)
    }
}
