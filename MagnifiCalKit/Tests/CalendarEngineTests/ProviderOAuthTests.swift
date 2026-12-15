@testable import CalendarEngine
import CryptoKit
import XCTest

extension CalendarProvider {
    var fixtureRegistration: ProviderRegistration {
        let client = self == .google ? "123-abc.apps.googleusercontent.com" : "abcd1234-1234-1234-1234-123412341234"
        return ProviderRegistration(provider: self, clientID: client)
    }
}

extension ProviderSignIn {
    var fixtureCallback: URL {
        URL(string: "\(redirect)?code=abc%2B%2F%3D&state=\(state)")!
    }
}

final class ProviderOAuthTests: XCTestCase {
    private let token: [String: Any] = ["access_token": "synthetic", "refresh_token": "synthetic+refresh",
                                        "expires_in": 3600, "token_type": "Bearer"]

    func testPublicClientsUseFreshVerifierAndState() throws {
        for provider in CalendarProvider.allCases {
            let first = try ProviderSignIn(provider.fixtureRegistration)
            let second = try ProviderSignIn(provider.fixtureRegistration)
            XCTAssertNotEqual(first.state, second.state)
            XCTAssertNotEqual(first.verifier, second.verifier)
            let url = first.authorizationURL
            XCTAssertFalse(url.absoluteString.contains(first.verifier))
            let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let query = Dictionary(uniqueKeysWithValues: items.compactMap { item in
                item.value.map { (item.name, $0) }
            })
            XCTAssertEqual(query["redirect_uri"], first.redirect.absoluteString)
            XCTAssertEqual(query["state"], first.state)
            XCTAssertEqual(query["code_challenge_method"], "S256")
            let hash = Data(SHA256.hash(data: Data(first.verifier.utf8))).base64EncodedString()
                .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
            XCTAssertEqual(query["code_challenge"], hash)
            XCTAssertNil(query["client_secret"])
            XCTAssertEqual(try first.validate(first.fixtureCallback), "abc+/=")
            XCTAssertThrowsError(try second.validate(first.fixtureCallback))
            XCTAssertThrowsError(try ProviderSignIn(ProviderRegistration(
                provider: provider,
                clientID: "evil://client"
            )))
            XCTAssertThrowsError(try ProviderSignIn(ProviderRegistration(provider: provider, clientID: "")))
        }
    }

    func testCallbackMustMatchExactRedirectAndHaveUniqueStateAndCode() async throws {
        for provider in CalendarProvider.allCases {
            let signIn = try ProviderSignIn(provider.fixtureRegistration)
            let callback = signIn.fixtureCallback.absoluteString
            let fixture = try ProviderFixture([])
            let oauth = ProviderOAuth(transport: fixture)
            for string in [callback + "&code=evil", callback + "&state=" + signIn.state,
                           callback + "#fragment", callback + "&error=invalid",
                           signIn.redirect.absoluteString + "?code=no-state",
                           "\(signIn.redirect)/unexpected?code=test&state=\(signIn.state)",
                           "https://other.invalid?code=test&state=\(signIn.state)"] {
                do {
                    _ = try await oauth.exchange(signIn, callback: XCTUnwrap(URL(string: string)))
                    XCTFail("Malformed OAuth redirect accepted")
                } catch { XCTAssertEqual(error as? ProviderFailure, .callback) }
            }
            let calls = await fixture.calls
            XCTAssertTrue(calls.isEmpty)
        }
    }

    func testExchangeBindsIssuerSubjectAndRefreshUsesRotatedSecret() async throws {
        for provider in CalendarProvider.allCases {
            let signIn = try ProviderSignIn(provider.fixtureRegistration)
            let profile = [provider == .google ? "sub" : "id": "subject", "email": "example@example.invalid",
                           "mail": "example@example.invalid"]
            var rotated = token
            rotated["refresh_token"] = "new/refresh"
            var unchanged = token
            unchanged["refresh_token"] = nil
            let fixture = try ProviderFixture([(200, token), (200, profile), (200, rotated), (200, unchanged)])
            let auth = ProviderOAuth(transport: fixture)
            var (account, tokens) = try await auth.exchange(signIn, callback: signIn.fixtureCallback)
            XCTAssertEqual(account.id, ExternalCalendarSnapshot.opaqueID(provider.rawValue, "subject"))
            XCTAssertEqual(account.label, "example@example.invalid")
            XCTAssertTrue(account.selected.isEmpty)
            XCTAssertEqual(account.refreshToken, "synthetic+refresh")
            XCTAssertEqual(tokens.accessToken, "synthetic")
            XCTAssertGreaterThan(tokens.expiry.timeIntervalSinceNow, 3500)
            tokens = try await auth.refresh(account)
            XCTAssertEqual(tokens.refreshToken, "new/refresh")
            account.refreshToken = tokens.refreshToken
            let latest = try await auth.refresh(account)
            XCTAssertEqual(latest.refreshToken, "new/refresh")
            let calls = await fixture.calls
            XCTAssertEqual(calls[0].url, signIn.registration.tokenEndpoint)
            XCTAssertEqual(calls[1].url, signIn.registration.identityEndpoint)
            XCTAssertEqual(calls[1].value(forHTTPHeaderField: "Authorization"), "Bearer synthetic")
            let first = try String(decoding: XCTUnwrap(calls[0].httpBody), as: UTF8.self)
            XCTAssertTrue(first.contains("code_verifier=" + signIn.verifier))
            XCTAssertTrue(first.contains("code=abc%2B%2F%3D"))
            XCTAssertFalse(first.contains("client_secret"))
            XCTAssertTrue(try String(decoding: XCTUnwrap(calls[2].httpBody), as: UTF8.self)
                .contains("synthetic%2Brefresh"))
            XCTAssertTrue(try String(decoding: XCTUnwrap(calls[3].httpBody), as: UTF8.self).contains("new%2Frefresh"))
        }
    }

    func testDeclinedScopesAndExpiredGrantsCannotReadCalendars() async throws {
        var partial = token
        partial["scope"] = "openid email"
        var missing = token
        missing["refresh_token"] = nil
        for (status, body, failure) in [(200, partial, ProviderFailure.consent), (200, missing, .consent),
                                        (400, ["error": "invalid_grant"], .reconnect),
                                        (400, ["error": "invalid_client"], .configuration)] {
            let fixture = try ProviderFixture([(status, body)])
            let signIn = try ProviderSignIn(CalendarProvider.google.fixtureRegistration)
            do {
                _ = try await ProviderOAuth(transport: fixture).exchange(signIn, callback: signIn.fixtureCallback)
                XCTFail("Missing authorization accepted")
            } catch { XCTAssertEqual(error as? ProviderFailure, failure) }
            let calls = await fixture.calls
            XCTAssertEqual(calls.count, 1)
        }
    }
}
