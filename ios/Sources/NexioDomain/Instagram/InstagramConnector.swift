import Foundation

/// Connecting, refreshing and disconnecting the Instagram account. The token lives in the Keychain only; the database
/// keeps the account name, type and expiry.
public struct InstagramConnector: Sendable {
    let api: InstagramApi
    let repository: InstagramRepository
    let credentials: CredentialStore
    let clock: NexioClock

    public init(api: InstagramApi, repository: InstagramRepository, credentials: CredentialStore, clock: NexioClock = .system) {
        self.api = api; self.repository = repository; self.credentials = credentials; self.clock = clock
    }

    /// Meta tokens last about 60 days and can be refreshed once they are a day old.
    public static let refreshWindowDays = 20

    public func connect(token: String, expiresInSeconds: Int64?) async throws -> InstagramAccount {
        let clean = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw InstagramException(Msg.igNoToken(), delivered: false) }
        let profile = try await api.profile(token: clean)
        try await credentials.put(CredentialAlias.instagramToken, clean)
        let now = clock.now()
        var account = InstagramAccount(igUserId: profile.id, username: profile.username, connectedAt: now)
        account.accountType = profile.accountType
        account.tokenExpiresAt = expiresInSeconds.map { now + $0 * 1000 }
        try await repository.saveAccount(account)
        return account
    }

    public func signIn(code: String, appId: String, redirectUri: String, facebookLogin: Bool = false) async throws -> InstagramAccount {
        guard let secret = try await credentials.get(CredentialAlias.metaAppSecret), !secret.isEmpty else {
            throw InstagramException(Msg.igConnectFirst(), delivered: false)
        }
        let token = facebookLogin
            ? try await api.exchangeFacebookCode(appId: appId, appSecret: secret, redirectUri: redirectUri, code: code)
            : try await api.exchangeCode(appId: appId, appSecret: secret, redirectUri: redirectUri, code: code)
        return try await connect(token: token.accessToken, expiresInSeconds: token.expiresInSeconds)
    }

    /// Refreshes when the token is inside the refresh window. Returns whether it did. A refusal marks the account for reconnecting.
    @discardableResult
    public func refreshIfNeeded() async throws -> Bool {
        guard var account = try await repository.account(), !account.needsReconnect, let expires = account.tokenExpiresAt,
              let token = try await credentials.get(CredentialAlias.instagramToken) else { return false }
        let now = clock.now()
        guard expires - now <= Int64(Self.refreshWindowDays) * 86_400_000 else { return false }
        do {
            let fresh = try await api.refreshToken(token: token)
            guard !fresh.accessToken.isEmpty else { return false }
            try await credentials.put(CredentialAlias.instagramToken, fresh.accessToken)
            account.tokenExpiresAt = fresh.expiresInSeconds.map { now + $0 * 1000 }
            try await repository.saveAccount(account)
            return true
        } catch let e as InstagramException where e.authFailure {
            account.needsReconnect = true
            try await repository.saveAccount(account)
            throw e
        }
    }

    public func disconnect() async throws {
        try await credentials.delete(CredentialAlias.instagramToken)
        try await repository.clearAccount()
    }
}
