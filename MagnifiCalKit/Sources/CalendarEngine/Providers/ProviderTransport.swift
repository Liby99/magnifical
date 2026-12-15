import Foundation

/// Injected in tests so even the sign-in and write paths never contact real calendars.
protocol ProviderTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

final class SecureProviderTransport: NSObject, ProviderTransport, URLSessionTaskDelegate {
    static let shared = SecureProviderTransport()

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (body, response) = try await session.data(for: request, delegate: self)
            guard let http = response as? HTTPURLResponse else { throw ProviderFailure.invalidResponse }
            return (body, http.statusCode)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw request.httpMethod == "GET" ? ProviderFailure.offline : ProviderFailure.uncertain
        }
    }

    /// OAuth codes, refresh tokens and Authorization headers must never follow redirects.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct ProviderClient: Sendable {
    typealias Object = [String: Any]
    let provider: CalendarProvider
    let token: String
    let transport: any ProviderTransport

    /// Percent-encode individual identifiers before joining path components. A calendar
    /// identifier may itself contain a slash, a query delimiter or a plus sign.
    func url(_ parts: [String], query: [String: String] = [:]) throws -> URL {
        let root = provider == .google ? "https://www.googleapis.com/calendar/v3/" :
            "https://graph.microsoft.com/v1.0/me/"
        let path = try parts.map { item in
            guard !item.isEmpty, item != ".", item != "..",
                  let encoded = item.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(
                      CharacterSet(charactersIn: "-._~")
                  )) else { throw ProviderFailure.invalidResponse }
            return encoded
        }.joined(separator: "/")
        guard var components = URLComponents(string: root + path) else { throw ProviderFailure.invalidResponse }
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) }
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw ProviderFailure.invalidResponse }
        return url
    }

    func request(_ url: URL, method: String = "GET", body: Object? = nil,
                 version: String? = nil) async throws -> Object {
        // Recheck the destination at the exact boundary where we attach the bearer.
        let service = provider == .google ? "www.googleapis.com" : "graph.microsoft.com"
        let authorized = provider == .google && url.host == "openidconnect.googleapis.com" && url.path == "/v1/userinfo"
        guard url.scheme == "https", url.port == nil, url.user == nil, url.password == nil, url.fragment == nil,
              url.host == service || authorized else { throw ProviderFailure.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 35)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if provider == .microsoft {
            request.setValue("IdType=\"ImmutableId\", outlook.timezone=\"UTC\"", forHTTPHeaderField: "Prefer")
        }
        if let version {
            request.setValue(version, forHTTPHeaderField: "If-Match")
        }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        try Task.checkCancellation()
        let (data, status) = try await transport.send(request)
        switch status {
        case 200 ... 299:
            if method == "DELETE" {
                guard status == 204 else { throw ProviderFailure.uncertain }
                return [:]
            }
            // 202 is pending and 206 is partial, even if the body resembles a
            // complete calendar page or a successful patch response.
            guard status == 200 || (method == "POST" && status == 201) else {
                throw method == "GET" ? ProviderFailure.incomplete : ProviderFailure.uncertain
            }
            guard let result = try? JSONSerialization.jsonObject(with: data) as? Object else {
                throw method == "GET" ? ProviderFailure.invalidResponse : ProviderFailure.uncertain
            }
            return result
        case 400:
            // Graph may signal an expired delta cursor with a 400 instead of
            // 410. Only that specific error permits restarting a bounded read.
            if provider == .microsoft, method == "GET", url.path.hasSuffix("/calendarView/delta"),
               let root = try? JSONSerialization.jsonObject(with: data) as? Object,
               let error = root["error"] as? Object,
               (error["code"] as? String)?.lowercased() == "syncstatenotfound" {
                throw ProviderFailure.gone
            }
            throw ProviderFailure.invalidResponse
        case 401: throw ProviderFailure.reconnect
        case 403:
            // Google also reports quota exhaustion as 403. Never surface the
            // raw error body, which can contain account or event details.
            if let root = try? JSONSerialization.jsonObject(with: data) as? Object,
               let error = root["error"] as? Object, let errors = error["errors"] as? [Object],
               errors.contains(where: { ["rateLimitExceeded", "userRateLimitExceeded", "quotaExceeded"]
                       .contains($0["reason"] as? String ?? "")
               }) {
                throw ProviderFailure.busy
            }
            throw ProviderFailure.noAccess
        case 404, 410: throw ProviderFailure.gone
        case 409, 412: throw ProviderFailure.conflict
        case 429: throw ProviderFailure.busy
        case 500 ... 599: throw method == "GET" ? ProviderFailure.busy : ProviderFailure.uncertain
        default: throw ProviderFailure.invalidResponse
        }
    }

    /// Microsoft returns an absolute URL. Accept only the original HTTPS collection
    /// (including the path) to prevent a continuation from redirecting our bearer.
    func continuation(_ link: String, for original: URL) throws -> URL {
        guard let value = URL(string: link), value.scheme == "https", value.host == original.host,
              value.port == nil, value.user == nil, value.password == nil, value.fragment == nil,
              value.path(percentEncoded: false) == original.path(percentEncoded: false), value.query != nil
        else { throw ProviderFailure.incomplete }
        return value
    }

    func pages(_ parts: [String], query: [String: String] = [:], cursor: String? = nil,
               apply: (Object) throws -> Void) async throws -> String? {
        let initial = try url(parts, query: query)
        var page = initial
        var parameters = query
        if let cursor {
            if provider == .google {
                parameters["timeMin"] = nil
                parameters["timeMax"] = nil
                parameters["syncToken"] = cursor
                page = try url(parts, query: parameters)
            } else {
                page = try continuation(cursor, for: initial)
            }
        }
        var visited = Set<URL>()
        while visited.count < 1000 && visited.insert(page).inserted {
            let result = try await request(page)
            // A cancelled URL request can still deliver its final page. Discard it
            // before decoding occurrences or committing any continuation cursor.
            try Task.checkCancellation()
            let google = provider == .google
            let next = result[google ? "nextPageToken" : "@odata.nextLink"]
            let last = result[google ? "nextSyncToken" : "@odata.deltaLink"]
            let key = google ? "items" : "value"
            // An explicit empty list completes a page. A continuation alone
            // cannot prove that the response included every event.
            guard let items = result[key] as? [Object] else { throw ProviderFailure.incomplete }
            for item in items {
                try apply(item)
            }
            guard let next else {
                guard let last else { return nil }
                guard let cursor = last as? String, !cursor.isEmpty else { throw ProviderFailure.incomplete }
                if !google {
                    _ = try continuation(cursor, for: initial)
                }
                return cursor
            }
            guard let link = next as? String, !link.isEmpty, last == nil else { throw ProviderFailure.incomplete }
            if google {
                parameters["pageToken"] = link
                page = try url(parts, query: parameters)
            } else {
                page = try continuation(link, for: initial)
            }
        }
        throw ProviderFailure.incomplete
    }
}
