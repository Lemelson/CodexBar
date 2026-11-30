import Foundation

public struct CodexExactResetCredit: Equatable, Sendable {
    public let id: String
    public let expiresAt: Date
    public let inventoryIDs: Set<String>

    public init(id: String, expiresAt: Date, inventoryIDs: Set<String>) {
        self.id = id
        self.expiresAt = expiresAt
        self.inventoryIDs = inventoryIDs
    }

    func matches(credits: [CodexRateLimitResetCredit], count: Int, now: Date) -> Bool {
        let available = CodexRateLimitResetCreditInventory(credits: credits, at: now).credits
        return self.expiresAt > now
            && count == available.count
            && count == self.inventoryIDs.count
            && Set(available.map(\.id)) == self.inventoryIDs
            && available.contains {
                $0.id == self.id && $0.expiresAt == self.expiresAt && $0.resetType == "codexRateLimits"
            }
    }
}

public enum CodexExactResetOutcome: String, Decodable, Sendable {
    case reset
    case alreadyRedeemed
    case nothingToReset
    case noCredit
}

struct CodexRPCResetInventory: Decodable {
    struct Summary: Decodable {
        let availableCount: Int
        let credits: [Credit]?
    }

    struct Credit: Decodable {
        let id: String
        let resetType: String
        let status: CodexRateLimitResetCreditStatus
        let grantedAt: TimeInterval
        let expiresAt: TimeInterval?

        var model: CodexRateLimitResetCredit {
            CodexRateLimitResetCredit(
                id: self.id, resetType: self.resetType, status: self.status,
                grantedAt: Date(timeIntervalSince1970: self.grantedAt),
                expiresAt: self.expiresAt.map(Date.init(timeIntervalSince1970:)),
                redeemStartedAt: nil, redeemedAt: nil, title: nil, description: nil)
        }
    }

    let accountId: String?
    let rateLimitResetCredits: Summary?

    func matchingCreditID(_ expected: CodexExactResetCredit, workspaceID: String, now: Date) -> String? {
        guard self.accountId == workspaceID,
              let summary = self.rateLimitResetCredits,
              let rows = summary.credits,
              expected.matches(credits: rows.map(\.model), count: summary.availableCount, now: now),
              let row = rows.first(where: { $0.model.id == expected.id }),
              !row.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return row.id
    }
}
