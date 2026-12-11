import Foundation

public struct Cost: Sendable, Equatable {
    public var actual: Double?; public var estimated: Double?; public var confidence: CostConfidence
}

public enum CostCalculator {
    static let million = 1_000_000.0

    public static func text(_ model: AIModel, _ usage: Usage) -> Cost {
        guard let inPrice = model.inputPricePerMTok, let outPrice = model.outputPricePerMTok else {
            return Cost(actual: nil, estimated: nil, confidence: .unpriced)
        }
        let amount = Double(usage.inputTokens) / million * inPrice + Double(usage.outputTokens) / million * outPrice
        return usage.exact ? Cost(actual: amount, estimated: nil, confidence: .measured) : Cost(actual: nil, estimated: amount, confidence: .estimated)
    }

    /// `exact` is true for counted units (images) and false for units we can only infer (video length).
    public static func units(_ unitPrice: Double?, units: Double, exact: Bool) -> Cost {
        guard let unitPrice else { return Cost(actual: nil, estimated: nil, confidence: .unpriced) }
        let amount = unitPrice * units
        return exact ? Cost(actual: amount, estimated: nil, confidence: .measured) : Cost(actual: nil, estimated: amount, confidence: .estimated)
    }

    /// Whether the model has the price this capability is billed by; without it a spending limit cannot see the cost.
    public static func hasPrice(_ model: AIModel, _ capability: Capability) -> Bool {
        switch capability {
        case .text, .vision: model.inputPricePerMTok != nil && model.outputPricePerMTok != nil
        case .image: model.pricePerImage != nil
        case .video: model.pricePerVideoSecond != nil
        case .speech: model.pricePerMChar != nil
        }
    }

    /// Rough token count for a provider that returns no usage. Always flagged ESTIMATED.
    public static func approximateTokens(_ text: String) -> Int64 { max(Int64(text.count / 4), 1) }
}

/// Aggregations behind the AI Expenses screen. Unpriced rows are counted, never treated as free.
public struct ExpenseSummary: Sendable {
    public var total, measured, estimated: Double
    public var unpricedRequests, failedRequests, requests: Int
    public var inputTokens, outputTokens: Int64
    public var images, videos: Int
    public var videoSeconds: Double
    public var costPerImage, costPerVideo: Double?
    public var byProvider, byModel, byAgent: [(key: String, value: Double)]

    public static func of(_ rows: [ExpenseRecord]) -> ExpenseSummary {
        func group(_ key: (ExpenseRecord) -> String) -> [(key: String, value: Double)] {
            Dictionary(grouping: rows, by: key).map { (key: $0.key, value: $0.value.reduce(0) { $0 + $1.amount }) }
                .sorted { $0.value > $1.value }
        }
        let images = rows.reduce(0) { $0 + $1.imageCount }
        let videos = rows.reduce(0) { $0 + $1.videoCount }
        return ExpenseSummary(
            total: rows.reduce(0) { $0 + $1.amount },
            measured: rows.reduce(0) { $0 + ($1.actualCost ?? 0) },
            estimated: rows.reduce(0) { $0 + ($1.estimatedCost ?? 0) },
            unpricedRequests: rows.filter { $0.succeeded && $0.confidence == .unpriced }.count,
            failedRequests: rows.filter { !$0.succeeded }.count,
            requests: rows.count,
            inputTokens: rows.reduce(0) { $0 + $1.inputTokens },
            outputTokens: rows.reduce(0) { $0 + $1.outputTokens },
            images: images, videos: videos,
            videoSeconds: rows.reduce(0) { $0 + $1.videoSeconds },
            costPerImage: images > 0 ? rows.filter { $0.imageCount > 0 }.reduce(0) { $0 + $1.amount } / Double(images) : nil,
            costPerVideo: videos > 0 ? rows.filter { $0.videoCount > 0 }.reduce(0) { $0 + $1.amount } / Double(videos) : nil,
            byProvider: group { $0.providerName },
            byModel: group { $0.modelId },
            byAgent: group { $0.agentRole?.title ?? "Other" }
        )
    }
}
