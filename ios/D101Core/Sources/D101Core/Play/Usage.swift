import Foundation

public struct TurnUsage: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(ts)-\(role)-\(model)" }
    public let ts: Int64
    public let role: String
    public let profileName: String
    public let model: String
    public let tokens: TokenUsage
    public let cost: Double?
    public let currency: String

    public init(ts: Int64, role: String, profileName: String, model: String, tokens: TokenUsage, cost: Double? = nil, currency: String = "¥") {
        self.ts = ts; self.role = role; self.profileName = profileName; self.model = model
        self.tokens = tokens; self.cost = cost; self.currency = currency
    }
}

public struct GameUsage: Codable, Equatable, Sendable {
    public static let maxTurns = 500
    public var turns: [TurnUsage]
    public var archived: TokenUsage
    public var archivedCosts: [String: Double]

    public init(turns: [TurnUsage] = [], archived: TokenUsage = .zero, archivedCosts: [String: Double] = [:]) {
        self.turns = turns; self.archived = archived; self.archivedCosts = archivedCosts
    }

    enum CodingKeys: String, CodingKey { case turns, archived, archivedCosts }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        turns = try c.decodeIfPresent([TurnUsage].self, forKey: .turns) ?? []
        archived = try c.decodeIfPresent(TokenUsage.self, forKey: .archived) ?? .zero
        archivedCosts = try c.decodeIfPresent([String: Double].self, forKey: .archivedCosts) ?? [:]
    }

    public var totalTokens: TokenUsage {
        turns.reduce(archived) { $0.add($1.tokens) }
    }

    public var totalCosts: [String: Double] {
        var result = archivedCosts
        for t in turns {
            guard let c = t.cost else { continue }
            let cur = t.currency.isEmpty ? "¥" : t.currency
            result[cur, default: 0] += c
        }
        return result
    }

    public var lastTurn: TurnUsage? { turns.last }

    public func adding(_ turn: TurnUsage) -> GameUsage {
        if turn.tokens.isEmpty { return self }
        var list = turns
        list.append(turn)
        var arch = archived
        var archCosts = archivedCosts
        while list.count > Self.maxTurns {
            let old = list.removeFirst()
            arch = arch.add(old.tokens)
            if let c = old.cost {
                let cur = old.currency.isEmpty ? "¥" : old.currency
                archCosts[cur, default: 0] += c
            }
        }
        return GameUsage(turns: list, archived: arch, archivedCosts: archCosts)
    }

    public static func formatCost(_ cost: Double, currency: String = "¥") -> String {
        let fmt = cost < 0.01 ? "%.4f" : "%.2f"
        return "\(currency)\(String(format: fmt, cost))"
    }

    public static func formatCosts(_ costs: [String: Double]) -> String {
        if costs.isEmpty { return "未设置单价" }
        return costs.sorted(by: { $0.key < $1.key }).map { formatCost($0.value, currency: $0.key) }.joined(separator: " + ")
    }
}
