import CryptoKit
import Foundation
import Security

public extension CalendarProvider {
    var configuredClientID: String {
        let key = self == .google ? "MagnifiCalGoogleClientID" : "MagnifiCalMicrosoftClientID"
        return Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }

    func redirectURI(clientID: String) -> String? {
        switch self {
        case .google:
            let suffix = ".apps.googleusercontent.com"
            let prefix = clientID.dropLast(suffix.count)
            guard clientID.hasSuffix(suffix), !prefix.isEmpty, prefix.utf8.count < 200,
                  prefix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
            return "com.googleusercontent.apps.\(prefix):/oauth2redirect"
        case .microsoft:
            guard UUID(uuidString: clientID) != nil else { return nil }
            return "msauth.dev.magnifical.calendar://auth"
        }
    }
}

struct ProviderRegistration: Codable, Sendable {
    let provider: CalendarProvider
    let clientID: String

    var scopes: [String] {
        switch provider {
        case .google:
            ["openid", "email", "https://www.googleapis.com/auth/calendar.events",
             "https://www.googleapis.com/auth/calendar.calendarlist.readonly"]
        case .microsoft:
            ["User.Read", "Calendars.ReadWrite", "offline_access"]
        }
    }

    var authorizationEndpoint: String {
        switch provider {
        case .google: "https://accounts.google.com/o/oauth2/v2/auth"
        case .microsoft: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
        }
    }

    var tokenEndpoint: URL {
        switch provider {
        case .google: URL(string: "https://oauth2.googleapis.com/token")!
        case .microsoft: URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/token")!
        }
    }

    var identityEndpoint: URL {
        switch provider {
        case .google: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!
        case .microsoft: URL(
                string: "https://graph.microsoft.com/v1.0/me?$select=id,mail,userPrincipalName,displayName"
            )!
        }
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func secureRandom() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ProviderFailure.callback
        }
        return Data(bytes)
    }
}

/// A short-lived installed-app PKCE attempt. The browser only receives the hash.
/// Verification precedes any request to the token endpoint.
struct ProviderSignIn: Sendable {
    let registration: ProviderRegistration
    let redirect: URL
    let verifier: String
    let state: String

    init(_ registration: ProviderRegistration) throws {
        guard let string = registration.provider.redirectURI(clientID: registration.clientID),
              let redirect = URL(string: string) else { throw ProviderFailure.configuration }
        self.registration = registration
        self.redirect = redirect
        verifier = try Data.secureRandom().base64URL
        state = try Data.secureRandom().base64URL
    }

    var authorizationURL: URL {
        let google = registration.provider == .google
        var components = URLComponents(string: registration.authorizationEndpoint)!
        components.queryItems = [
            .init(name: "client_id", value: registration.clientID),
            .init(name: "redirect_uri", value: redirect.absoluteString),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: registration.scopes.joined(separator: " ")),
            .init(name: "state", value: state),
            .init(name: "code_challenge", value: Data(SHA256.hash(data: Data(verifier.utf8))).base64URL),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "prompt", value: google ? "consent select_account" : "select_account"),
        ]
        if google {
            components.queryItems?.append(.init(name: "access_type", value: "offline"))
        }
        return components.url!
    }

    func validate(_ callback: URL) throws -> String {
        guard var components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              let parameters = components.queryItems else { throw ProviderFailure.callback }
        components.query = nil
        guard components.url == redirect,
              parameters.filter({ $0.name == "state" }).map(\.value) == [state] else {
            throw ProviderFailure.callback
        }
        if let error = parameters.first(where: { $0.name == "error" }) {
            throw error.value == "access_denied" ? ProviderFailure.consent : ProviderFailure.callback
        }
        let codes = parameters.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes[0].value, !code.isEmpty else { throw ProviderFailure.callback }
        return code
    }
}

struct ProviderTokens: Sendable {
    let accessToken: String
    let refreshToken: String
    let expiry: Date

    func client(_ provider: CalendarProvider, transport: any ProviderTransport) -> ProviderClient {
        ProviderClient(provider: provider, token: accessToken, transport: transport)
    }
}

struct ProviderOAuth: Sendable {
    let transport: any ProviderTransport

    func exchange(_ signIn: ProviderSignIn, callback: URL) async throws -> (ProviderConnection, ProviderTokens) {
        let code = try signIn.validate(callback)
        let registration = signIn.registration
        let tokens = try await obtain(registration, fields: [
            "grant_type": "authorization_code", "code": code, "code_verifier": signIn.verifier,
            "redirect_uri": signIn.redirect.absoluteString,
        ])
        // Query the issuer with the bearer rather than trusting claims decoded
        // locally from an unverified token, or keying an account by a mutable email.
        let client = tokens.client(registration.provider, transport: transport)
        let profile = try await client.request(registration.identityEndpoint)
        let google = registration.provider == .google
        guard let subject = profile[google ? "sub" : "id"] as? String, !subject.isEmpty else {
            throw ProviderFailure.invalidResponse
        }
        let id = ExternalCalendarSnapshot.opaqueID(registration.provider.rawValue, subject)
        let label = profile[google ? "email" : "mail"] as? String ??
            profile["userPrincipalName"] as? String ?? profile["displayName"] as? String ??
            registration.provider.title
        let account = ProviderConnection(id: id, registration: registration, label: label,
                                         refreshToken: tokens.refreshToken, selected: [:])
        return (account, tokens)
    }

    func refresh(_ account: ProviderConnection) async throws -> ProviderTokens {
        try await obtain(account.registration, fields: [
            "grant_type": "refresh_token", "refresh_token": account.refreshToken,
        ])
    }

    private func obtain(_ registration: ProviderRegistration, fields: [String: String]) async throws -> ProviderTokens {
        let form = fields.merging(["client_id": registration.clientID]) { _, new in new }
        func escape(_ string: String) -> String {
            string.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(
                CharacterSet(charactersIn: "-._~")
            ))!
        }
        var request = URLRequest(url: registration.tokenEndpoint, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form.map { "\(escape($0.key))=\(escape($0.value))" }.joined(separator: "&").utf8)
        let response: (Data, Int)
        do {
            response = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch { throw ProviderFailure.offline }
        let (data, status) = response
        if status == 429 || status >= 500 {
            throw ProviderFailure.busy
        }
        guard let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderFailure.invalidResponse
        }
        if result["error"] as? String == "invalid_client" {
            throw ProviderFailure.configuration
        }
        guard status == 200 else { throw ProviderFailure.reconnect }
        guard let access = result["access_token"] as? String, !access.isEmpty,
              (result["token_type"] as? String)?.lowercased() == "bearer",
              let expires = result["expires_in"] as? TimeInterval, expires > 0 else {
            throw ProviderFailure.invalidResponse
        }
        // Issuers may rotate refresh tokens or omit them on a refresh.
        guard let refresh = (result["refresh_token"] as? String) ?? fields["refresh_token"], !refresh.isEmpty else {
            throw ProviderFailure.consent
        }
        if let scope = result["scope"] as? String {
            let graph = "https://graph.microsoft.com/"
            let granted = Set(scope.lowercased().split(separator: " ").map {
                registration.provider == .microsoft && $0
                    .hasPrefix(graph) ? String($0.dropFirst(graph.count)) : String($0)
            })
            let required = registration.scopes.filter { !["openid", "email", "offline_access"].contains($0) }
            guard required.allSatisfy({ granted.contains($0.lowercased()) }) else { throw ProviderFailure.consent }
        }
        return ProviderTokens(accessToken: access, refreshToken: refresh, expiry: Date().addingTimeInterval(expires))
    }
}
