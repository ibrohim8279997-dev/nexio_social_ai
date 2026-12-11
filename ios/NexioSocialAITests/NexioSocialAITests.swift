import Testing
import Foundation
@testable import NexioData
import NexioDomain

/// Runs inside the app (TEST_HOST), because the Keychain needs the app's entitlements; a bare package test bundle gets -34018.
/// Each test uses its own Keychain service name, so runs never touch the app's real credentials.
struct KeychainCredentialStoreTests {
    private func makeStore() -> KeychainCredentialStore {
        KeychainCredentialStore(service: "com.nexiolab.socialai.tests.\(UUID().uuidString)")
    }

    @Test func storesAndReadsASecret() async throws {
        let store = makeStore()
        try await store.put("provider.1", "sk-test-1234567890")
        #expect(try await store.get("provider.1") == "sk-test-1234567890")
        #expect(try await store.has("provider.1"))
        try await store.delete("provider.1")
    }

    @Test func replacingASecretKeepsOnlyTheNewOne() async throws {
        let store = makeStore()
        try await store.put("provider.2", "old-secret-value")
        try await store.put("provider.2", "new-secret-value")
        #expect(try await store.get("provider.2") == "new-secret-value")
        try await store.delete("provider.2")
    }

    @Test func deleteRemovesTheSecretAndIsSafeToRepeat() async throws {
        let store = makeStore()
        try await store.put("provider.3", "secret-to-delete")
        try await store.delete("provider.3")
        #expect(try await store.get("provider.3") == nil)
        #expect(try await !store.has("provider.3"))
        try await store.delete("provider.3")   // deleting a missing item is not an error
    }

    @Test func missingSecretReadsAsNil() async throws {
        let store = makeStore()
        #expect(try await store.get("provider.404") == nil)
        #expect(try await store.masked("provider.404") == nil)
    }

    @Test func maskedFormNeverContainsTheSecret() async throws {
        let store = makeStore()
        let secret = "sk-live-abcdefghijklmnop"
        try await store.put("provider.4", secret)
        let masked = try #require(try await store.masked("provider.4"))
        #expect(masked.hasSuffix("mnop"))
        #expect(!masked.contains("abcdefgh"))
        try await store.delete("provider.4")
    }

    @Test func shortSecretsAreFullyHidden() {
        #expect(KeychainCredentialStore.mask("short") == "••••••••")
    }

    @Test(arguments: ["", "a b", "../etc/passwd", "key;drop", "é"])
    func rejectsUnsafeAliases(_ alias: String) async {
        let store = makeStore()
        await #expect(throws: CredentialError.self) { try await store.put(alias, "x") }
    }

    @Test func differentServicesDoNotShareSecrets() async throws {
        let a = makeStore(), b = makeStore()
        try await a.put("provider.5", "only-in-a")
        #expect(try await b.get("provider.5") == nil)
        try await a.delete("provider.5")
    }
}
