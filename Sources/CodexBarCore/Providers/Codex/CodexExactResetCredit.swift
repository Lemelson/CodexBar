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
                $0.id == self.id && $0.resetType == "codexRateLimits"
                    && $0.expiresAt?.timeIntervalSince1970.rounded(.down)
                    == self.expiresAt.timeIntervalSince1970.rounded(.down)
            }
    }
}

public enum CodexExactResetOutcome: String, Decodable, Sendable {
    case reset
    case alreadyRedeemed
    case nothingToReset
    case noCredit
}

public enum CodexExactResetResult: Equatable, Sendable {
    case changed
    case skipped
    case finished(CodexExactResetOutcome)
}

struct CodexRPCResetInventory: Decodable, Sendable {
    struct Summary: Decodable, Sendable {
        let availableCount: Int
        let credits: [Credit]?
    }

    struct Credit: Decodable, Sendable {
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

    func matchingCredit(_ expected: CodexExactResetCredit, workspaceID: String, now: Date) -> Credit? {
        guard let workspace = ManagedCodexAccount.normalizeWorkspaceAccountID(workspaceID),
              ManagedCodexAccount.normalizeWorkspaceAccountID(self.accountId) == workspace,
              let summary = self.rateLimitResetCredits,
              let rows = summary.credits,
              expected.matches(credits: rows.map(\.model), count: summary.availableCount, now: now),
              let row = rows.first(where: { $0.model.id == expected.id }),
              !row.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return row
    }
}

enum CodexExactResetRequest {
    static func run(
        expected: CodexExactResetCredit,
        email: String,
        workspaceID: String,
        now: @Sendable () -> Date = { Date() },
        readEmail: @Sendable () async throws -> String?,
        readInventory: @Sendable () async throws -> CodexRPCResetInventory,
        maySubmit: @MainActor @Sendable (Date) -> Bool,
        consume: @Sendable (String) async throws -> CodexExactResetOutcome) async throws -> CodexExactResetResult
    {
        guard expected.expiresAt > now() else { return .skipped }
        guard let actualEmail = try await readEmail(),
              actualEmail.caseInsensitiveCompare(email) == .orderedSame
        else { return .changed }

        let inventory = try await readInventory()
        guard let row = inventory.matchingCredit(expected, workspaceID: workspaceID, now: now()),
              let seconds = row.expiresAt
        else { return .changed }

        let deadline = min(expected.expiresAt, Date(timeIntervalSince1970: seconds))
        try Task.checkCancellation()
        guard deadline > now(), await maySubmit(deadline), deadline > now() else { return .skipped }
        try Task.checkCancellation()
        return try await .finished(consume(row.id))
    }
}
