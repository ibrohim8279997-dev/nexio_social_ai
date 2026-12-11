import Testing
import Foundation
import NexioDomain
@testable import NexioData
@testable import NexioUI

struct ProviderAddressTests {
    @Test func aVersionSuffixOrTrailingSlashDoesNotBreakTheModelList() {
        let n = DefaultAiClientFactory.normalizedBase
        #expect(n("https://api.openai.com/v1") == "https://api.openai.com")
        #expect(n("https://api.openai.com/v1/") == "https://api.openai.com")
        #expect(n(" https://api.anthropic.com/v1 ") == "https://api.anthropic.com")
        #expect(n("https://generativelanguage.googleapis.com/v1beta") == "https://generativelanguage.googleapis.com")
        #expect(n("https://api.groq.com/openai/v1") == "https://api.groq.com/openai")
        #expect(n("https://api.anthropic.com/v1/messages") == "https://api.anthropic.com")
        #expect(n("https://api.openai.com/v1/chat/completions") == "https://api.openai.com")
        #expect(n("https://api.groq.com/openai/v1/chat/completions") == "https://api.groq.com/openai")
        #expect(n("https://api.anthropic.com") == "https://api.anthropic.com")
        #expect(n("https://proxy.example.com/gateway") == "https://proxy.example.com/gateway")
    }
}

struct ErrorHintsTests {
    @Test func aRateLimitFromAnyProviderGetsAnExplanationAndKeepsTheOriginalMessage() {
        let message = "Rate limit exceeded for model some video model"
        let explained = ErrorHints.explained(message)
        #expect(explained.hasPrefix(message) && explained.count > message.count + 40)
        #expect(ErrorHints.hint(for: "You exceeded your current quota") != nil && ErrorHints.hint(for: "RESOURCE_EXHAUSTED") != nil)
    }

    @Test func keyAndMissingModelProblemsGetTheirOwnHints() {
        #expect(ErrorHints.hint(for: "API key not valid. Please pass a valid API key.") != nil)
        #expect(ErrorHints.hint(for: "models/xyz is not found for API version v1beta") != nil)
        #expect(ErrorHints.hint(for: "The provider is down") == nil)         // no guessing when the cause is unknown
        #expect(ErrorHints.explained("The provider is down") == "The provider is down")
    }
}
