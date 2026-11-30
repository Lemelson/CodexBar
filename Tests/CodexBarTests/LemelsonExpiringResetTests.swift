import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct LemelsonExpiringResetTests {
    @Test(arguments: [
        (3601.0, nil), (3600, 60), (1801, 60), (1800, 30), (900, 15), (300, 5), (0, nil),
    ] as [(TimeInterval, Int?)])
    func stage(_ remaining: TimeInterval, _ expected: Int?) {
        #expect(LemelsonResetReminderStage.minutes(remaining: remaining) == expected)
    }

    @Test
    func automaticRequiresAnEarlierWarningAndAnUnexpiredCredit() {
        let now = Date(timeIntervalSince1970: 10000)
        let expiry = now.addingTimeInterval(290)
        #expect(!LemelsonResetReminderStage.canApplyAutomatically(
            firstShown: now, expiresAt: expiry, availableCredits: 1, now: now))
        #expect(LemelsonResetReminderStage.canApplyAutomatically(
            firstShown: now.addingTimeInterval(-60), expiresAt: expiry, availableCredits: 1, now: now))
        #expect(!LemelsonResetReminderStage.canApplyAutomatically(
            firstShown: now.addingTimeInterval(-60), expiresAt: now, availableCredits: 1, now: now))
        #expect(!LemelsonResetReminderStage.canApplyAutomatically(
            firstShown: now.addingTimeInterval(-60), expiresAt: expiry, availableCredits: 2, now: now))
    }

    @Test
    func freshInventoryMustMatchTheWarnedInventoryAndCredit() {
        let now = Date(timeIntervalSince1970: 10000)
        let expiry = now.addingTimeInterval(290)
        let target = Self.credit("target", expiry: expiry)
        let other = Self.credit("other", expiry: now.addingTimeInterval(3600))
        let expected = CodexExactResetCredit(id: target.id, expiresAt: expiry, inventoryIDs: [target.id, other.id])
        #expect(expected.matches(credits: [other, target], count: 2, now: now))
        #expect(!expected.matches(credits: [other], count: 1, now: now))
        #expect(!expected.matches(credits: [target], count: 1, now: now))
        #expect(!expected.matches(credits: [other, target], count: 3, now: now))
        #expect(!expected.matches(credits: [other, target], count: 2, now: expiry))
        #expect(!expected.matches(credits: [other, Self.credit("replacement", expiry: expiry)], count: 2, now: now))
        #expect(!expected.matches(
            credits: [other, Self.credit("target", expiry: expiry.addingTimeInterval(1))], count: 2, now: now))
    }

    @Test
    func appServerInventoryKeepsRawIDOnlyForTheExactRPCRequest() throws {
        let json = """
        {
          "accountId": "workspace",
          "rateLimitResetCredits": {
            "availableCount": 1,
            "credits": [{
              "id": "rpc-credit", "resetType": "codexRateLimits", "status": "available",
              "grantedAt": 7000, "expiresAt": 10290
            }]
          }
        }
        """
        let inventory = try JSONDecoder().decode(CodexRPCResetInventory.self, from: Data(json.utf8))
        let credit = try #require(inventory.rateLimitResetCredits?.credits?.first)
        let expiry = Date(timeIntervalSince1970: 10290)
        let expected = Self.credit("rpc-credit", expiry: expiry)
        #expect(inventory.accountId == "workspace")
        #expect(credit.id == "rpc-credit")
        #expect(credit.model.id == expected.id)
        #expect(credit.model.id != credit.id)
        #expect(credit.model.expiresAt == expiry)
        let now = Date(timeIntervalSince1970: 10000)
        let selected = CodexExactResetCredit(id: expected.id, expiresAt: expiry, inventoryIDs: [expected.id])
        #expect(inventory.matchingCreditID(selected, workspaceID: "workspace", now: now) == "rpc-credit")
        #expect(inventory.matchingCreditID(selected, workspaceID: "other-workspace", now: now) == nil)
        #expect(inventory.matchingCreditID(selected, workspaceID: "workspace", now: expiry) == nil)
    }

    private static func credit(_ id: String, expiry: Date) -> CodexRateLimitResetCredit {
        CodexRateLimitResetCredit(
            id: id, resetType: "codexRateLimits", status: .available,
            grantedAt: expiry.addingTimeInterval(-3600), expiresAt: expiry,
            redeemStartedAt: nil, redeemedAt: nil, title: nil, description: nil)
    }
}
