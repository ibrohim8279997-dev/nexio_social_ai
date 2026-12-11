import Testing
import Foundation
import NexioDomain
import NexioStore
@testable import NexioData
@testable import NexioUI

// MARK: - Helpers

/// Answers the Graph adapter's requests from a closure, so no real network is used.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, String))?
    nonisolated(unsafe) static var seen: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var req = request
        if let stream = request.httpBodyStream {   // URLProtocol receives bodies as streams; read it back for inspection
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            req.httpBody = data
        }
        Self.seen.append(req)
        let (code, body) = Self.handler?(req) ?? (500, "{}")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: c)
    }
}

final class FakeInstagramApi: InstagramApi, @unchecked Sendable {
    var profileResult: Result<IgProfile, InstagramException> = .success(IgProfile(id: "17841", username: "nexiocafe", accountType: "BUSINESS"))
    var refreshResult: Result<IgToken, InstagramException> = .success(IgToken(accessToken: "refreshed", expiresInSeconds: 5_184_000))
    var exchanged: [(appId: String, secret: String, redirect: String, code: String)] = []
    var exchangeResult = IgToken(accessToken: "long-token", expiresInSeconds: 5_184_000)
    func profile(token: String) async throws -> IgProfile { try profileResult.get() }
    func createContainer(token: String, igUserId: String, kind: ContainerKind, mediaUrl: String, caption: String) async throws -> String { "c" }
    func createCarouselItem(token: String, igUserId: String, imageUrl: String) async throws -> String { "i" }
    func createCarousel(token: String, igUserId: String, childIds: [String], caption: String) async throws -> String { "car" }
    func containerState(token: String, containerId: String) async throws -> ContainerState { ContainerState(.finished) }
    func publish(token: String, igUserId: String, containerId: String) async throws -> String { "m" }
    func permalink(token: String, mediaId: String) async throws -> String? { nil }
    func recentMedia(token: String, igUserId: String) async throws -> [IgMedia] { [] }
    func insights(token: String, mediaId: String) async throws -> [String: Double] { [:] }
    func refreshToken(token: String) async throws -> IgToken { try refreshResult.get() }
    func exchangeCode(appId: String, appSecret: String, redirectUri: String, code: String) async throws -> IgToken {
        exchanged.append((appId, appSecret, redirectUri, code)); return exchangeResult
    }
}

// MARK: - Authorization

struct InstagramAuthTests {
    private let now = Date(timeIntervalSince1970: 2_000_000)

    @Test func theAuthorizationAddressCarriesScopesAStateAndTheRedirect() throws {
        let request = try #require(InstagramAuth.start(appId: "123", redirectUri: "https://example.com/cb", now: now))
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(request.url.host == "www.instagram.com" && request.url.path == "/oauth/authorize")
        #expect(items["client_id"] == "123" && items["response_type"] == "code" && items["redirect_uri"] == "https://example.com/cb")
        #expect(items["scope"] == "instagram_business_basic,instagram_business_content_publish,instagram_business_manage_insights")
        #expect(items["state"] == request.state && request.state.count == 32)
    }

    @Test func everyAttemptGetsItsOwnState() throws {
        let a = try #require(InstagramAuth.start(appId: "1", redirectUri: "https://x.com/cb", now: now))
        let b = try #require(InstagramAuth.start(appId: "1", redirectUri: "https://x.com/cb", now: now))
        #expect(a.state != b.state)
    }

    @Test(arguments: [("", "https://x.com"), ("1", "http://x.com/cb"), ("1", "nexio://cb"), ("1", ""), ("  ", "https://x.com/cb")])
    func anAddressMetaWouldRefuseIsNotBuilt(appId: String, redirect: String) {
        #expect(InstagramAuth.start(appId: appId, redirectUri: redirect, now: now) == nil)
    }

    @Test func aMatchingRedirectYieldsTheCodeWithoutTheTrailingMarker() throws {
        let r = try #require(InstagramAuth.start(appId: "1", redirectUri: "https://x.com/cb", now: now))
        #expect(InstagramAuth.parse("https://x.com/cb?code=AQD123&state=\(r.state)#_", expecting: r, now: now.addingTimeInterval(30)) == .code("AQD123"))
        #expect(InstagramAuth.parse("code=AQD123%23_&state=\(r.state)", expecting: r, now: now.addingTimeInterval(30)) == .code("AQD123"))
    }

    @Test func theAddressTheRedirectPageOpensOnIosIsAccepted() throws {
        let r = try #require(InstagramAuth.start(appId: "1", redirectUri: "https://x.com/cb", now: now))
        #expect(InstagramAuth.callbackScheme == "nexio-instagram")
        #expect(InstagramAuth.parse("\(InstagramAuth.callbackScheme)://oauth?code=AQD123&state=\(r.state)#_", expecting: r, now: now.addingTimeInterval(30)) == .code("AQD123"))
        #expect(InstagramAuth.parse("\(InstagramAuth.callbackScheme)://oauth?error=access_denied&error_description=User+denied&state=\(r.state)", expecting: r, now: now) == .denied("User denied"))
    }

    @Test func aWrongOrMissingStateIsRefused() throws {
        let r = try #require(InstagramAuth.start(appId: "1", redirectUri: "https://x.com/cb", now: now))
        #expect(InstagramAuth.parse("https://x.com/cb?code=AQD&state=forged", expecting: r, now: now) == .rejected)
        #expect(InstagramAuth.parse("https://x.com/cb?code=AQD", expecting: r, now: now) == .rejected)
        #expect(InstagramAuth.parse("just some text", expecting: r, now: now) == .rejected)
    }

    @Test func anOldAttemptIsRefusedEvenWithTheRightState() throws {
        let r = try #require(InstagramAuth.start(appId: "1", redirectUri: "https://x.com/cb", now: now))
        let late = now.addingTimeInterval(InstagramAuth.lifetime + 1)
        #expect(InstagramAuth.parse("https://x.com/cb?code=AQD&state=\(r.state)", expecting: r, now: late) == .rejected)
    }

    @Test func aDeniedSignInIsReportedAsDeniedOnlyWhenTheStateMatches() throws {
        let r = try #require(InstagramAuth.start(appId: "1", redirectUri: "https://x.com/cb", now: now))
        #expect(InstagramAuth.parse("https://x.com/cb?error=access_denied&error_description=User+denied&state=\(r.state)", expecting: r, now: now) == .denied("User denied"))
        #expect(InstagramAuth.parse("https://x.com/cb?error=access_denied&state=other", expecting: r, now: now) == .rejected)
    }
}

// MARK: - Connector

struct InstagramConnectorTests {
    private func make(api: FakeInstagramApi = FakeInstagramApi(), now: Int64 = 1_000_000_000_000) throws -> (InstagramConnector, FakeInstagramApi, SqlInstagramRepository, MemoryCredentials) {
        let repo = SqlInstagramRepository(try NexioDatabase.inMemory()), creds = MemoryCredentials()
        return (InstagramConnector(api: api, repository: repo, credentials: creds, clock: NexioClock(nowMillis: { now })), api, repo, creds)
    }

    @Test func connectingStoresTheTokenInTheKeychainAndTheNameInTheDatabase() async throws {
        let (connector, _, repo, creds) = try make()
        let account = try await connector.connect(token: "  tok-123  ", expiresInSeconds: 3600)
        #expect(account.username == "nexiocafe" && account.accountType == "BUSINESS")
        #expect(try await creds.get(CredentialAlias.instagramToken) == "tok-123")
        let saved = try #require(try await repo.account())
        #expect(saved.igUserId == "17841" && saved.tokenExpiresAt == 1_000_000_000_000 + 3_600_000)
    }

    @Test func aTokenInstagramRefusesStoresNothing() async throws {
        let api = FakeInstagramApi(); api.profileResult = .failure(InstagramException("bad token", delivered: true, authFailure: true))
        let (connector, _, repo, creds) = try make(api: api)
        await #expect(throws: InstagramException.self) { try await connector.connect(token: "tok", expiresInSeconds: nil) }
        #expect(try await creds.get(CredentialAlias.instagramToken) == nil)
        #expect(try await repo.account() == nil)
    }

    @Test func anEmptyTokenIsRefusedWithoutAskingInstagram() async throws {
        let (connector, _, _, _) = try make()
        await #expect(throws: InstagramException.self) { try await connector.connect(token: "   ", expiresInSeconds: nil) }
    }

    @Test func signingInNeedsTheSavedAppSecretAndPassesItToTheExchange() async throws {
        let (connector, api, _, creds) = try make()
        await #expect(throws: InstagramException.self) { try await connector.signIn(code: "AQD", appId: "123", redirectUri: "https://x.com/cb") }
        try await creds.put(CredentialAlias.metaAppSecret, "s3cret")
        let account = try await connector.signIn(code: "AQD", appId: "123", redirectUri: "https://x.com/cb")
        #expect(account.username == "nexiocafe")
        #expect(api.exchanged.count == 1 && api.exchanged[0].secret == "s3cret" && api.exchanged[0].code == "AQD")
        #expect(try await creds.get(CredentialAlias.instagramToken) == "long-token")
    }

    @Test func aTokenFarFromExpiryIsNotRefreshed() async throws {
        let (connector, _, repo, creds) = try make()
        _ = try await connector.connect(token: "tok", expiresInSeconds: 50 * 86_400)
        #expect(try await connector.refreshIfNeeded() == false)
        #expect(try await creds.get(CredentialAlias.instagramToken) == "tok")
        #expect(try await repo.account()?.needsReconnect == false)
    }

    @Test func aTokenNearExpiryIsRefreshedAndTheNewExpiryIsStored() async throws {
        let (connector, _, repo, creds) = try make()
        _ = try await connector.connect(token: "tok", expiresInSeconds: 10 * 86_400)
        #expect(try await connector.refreshIfNeeded() == true)
        #expect(try await creds.get(CredentialAlias.instagramToken) == "refreshed")
        #expect(try await repo.account()?.tokenExpiresAt == 1_000_000_000_000 + 5_184_000_000)
    }

    @Test func aRefusedRefreshMarksTheAccountForReconnecting() async throws {
        let api = FakeInstagramApi()
        let (connector, _, repo, _) = try make(api: api)
        _ = try await connector.connect(token: "tok", expiresInSeconds: 5 * 86_400)
        api.refreshResult = .failure(InstagramException("expired", delivered: true, authFailure: true))
        await #expect(throws: InstagramException.self) { try await connector.refreshIfNeeded() }
        #expect(try await repo.account()?.needsReconnect == true)
    }

    @Test func aPastedTokenWithNoKnownExpiryIsNeverRefreshed() async throws {
        let (connector, _, _, _) = try make()
        _ = try await connector.connect(token: "tok", expiresInSeconds: nil)
        #expect(try await connector.refreshIfNeeded() == false)
    }

    @Test func disconnectingDeletesTheTokenAndTheAccount() async throws {
        let (connector, _, repo, creds) = try make()
        _ = try await connector.connect(token: "tok", expiresInSeconds: 100)
        try await connector.disconnect()
        #expect(try await creds.get(CredentialAlias.instagramToken) == nil)
        #expect(try await repo.account() == nil)
    }
}

// MARK: - Graph adapter against Meta's documented shapes

@Suite(.serialized) struct GraphInstagramApiTests {
    private func api() -> GraphInstagramApi { GraphInstagramApi(session: StubProtocol.session()) }

    @Test func theDefaultVersionMatchesThePublishedDocumentation() async throws {
        StubProtocol.seen = []
        StubProtocol.handler = { _ in (200, #"{"id":"1","username":"u","account_type":"BUSINESS"}"#) }
        _ = try await api().profile(token: "tok")
        let url = try #require(StubProtocol.seen.first?.url)
        #expect(url.host == "graph.instagram.com" && url.path.hasPrefix("/v27.0/"))
    }

    @Test func theCodeExchangeAcceptsMetasWrappedAnswer() async throws {
        StubProtocol.seen = []
        StubProtocol.handler = { req in
            if req.url?.host == "api.instagram.com" { return (200, #"{"data":[{"access_token":"short","user_id":"42","permissions":"instagram_business_basic"}]}"#) }
            return (200, #"{"access_token":"long","expires_in":5183944}"#)
        }
        let token = try await api().exchangeCode(appId: "1", appSecret: "sec", redirectUri: "https://x.com/cb", code: "AQD#_")
        #expect(token.accessToken == "long" && token.userId == "42" && token.expiresInSeconds == 5_183_944)
        let first = try #require(StubProtocol.seen.first)
        #expect(first.url?.absoluteString == "https://api.instagram.com/oauth/access_token" && first.httpMethod == "POST")
        let body = String(decoding: first.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("grant_type=authorization_code") && body.contains("code=AQD") && !body.contains("%23_") && !body.contains("#_"))
        let second = try #require(StubProtocol.seen.last)
        #expect(second.url?.host == "graph.instagram.com" && second.url?.path == "/access_token")
        #expect(second.url?.query?.contains("grant_type=ig_exchange_token") == true)
        #expect(second.value(forHTTPHeaderField: "Authorization") == "Bearer short")   // the short token is not put in the address
    }

    @Test func theCodeExchangeStillAcceptsTheOlderFlatAnswer() async throws {
        StubProtocol.handler = { req in
            req.url?.host == "api.instagram.com" ? (200, #"{"access_token":"short","user_id":"7"}"#) : (200, #"{"access_token":"long","expires_in":100}"#)
        }
        let token = try await api().exchangeCode(appId: "1", appSecret: "sec", redirectUri: "https://x.com/cb", code: "AQD")
        #expect(token.accessToken == "long" && token.userId == "7")
    }

    @Test func anAnswerWithoutATokenIsAnError() async throws {
        StubProtocol.handler = { _ in (200, #"{"data":[]}"#) }
        await #expect(throws: InstagramException.self) { try await api().exchangeCode(appId: "1", appSecret: "s", redirectUri: "https://x.com/cb", code: "c") }
    }

    @Test func theRefreshUsesTheDocumentedEndpoint() async throws {
        StubProtocol.seen = []
        StubProtocol.handler = { _ in (200, #"{"access_token":"new","token_type":"bearer","expires_in":5184000}"#) }
        let token = try await api().refreshToken(token: "old")
        #expect(token.accessToken == "new" && token.expiresInSeconds == 5_184_000)
        let url = try #require(StubProtocol.seen.first?.url)
        #expect(url.path == "/refresh_access_token" && url.query?.contains("grant_type=ig_refresh_token") == true)
    }

    @Test func anAuthFailureFromMetaIsMarkedSoTheAccountCanBeReconnected() async throws {
        StubProtocol.handler = { _ in (400, #"{"error":{"message":"Invalid OAuth access token","code":190}}"#) }
        let error = await #expect(throws: InstagramException.self) { try await api().profile(token: "bad") }
        #expect(error?.authFailure == true && error?.delivered == true)
    }

    @Test func aServerErrorIsNotProofThatNothingHappened() async throws {
        StubProtocol.handler = { _ in (503, "{}") }
        let error = await #expect(throws: InstagramException.self) { try await api().publish(token: "t", igUserId: "1", containerId: "c") }
        #expect(error?.delivered == false)    // so the publisher never blindly sends it again
    }
}

struct InstagramAuthPasteTests {
    @Test(arguments: ["just some text", "  ", "https://x.com/cb?code=a b&state=c d", "?%%%&=&&=x", "code=ünïcode&state=\u{0}", "http://[::1", "😀?😀=😀"])
    func anyPastedTextIsHandledWithoutCrashing(_ text: String) throws {
        let r = try #require(InstagramAuth.start(appId: "1", redirectUri: "https://x.com/cb"))
        #expect(InstagramAuth.parse(text, expecting: r) == .rejected)
    }
}
