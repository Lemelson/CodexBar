import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct LemelsonExpiringResetTests {
    @Test(arguments: [
        (86401.0, nil), (86400, 1440), (28801, 1440), (28800, 480),
        (7200, 120), (3600, 60), (1800, 30), (900, 15), (301, 15), (300, nil), (0, nil),
    ] as [(TimeInterval, Int?)])
    func notificationStage(_ remaining: TimeInterval, _ expected: Int?) {
        #expect(LemelsonResetReminderStage.notificationMinutes(remaining: remaining) == expected)
    }

    @Test
    func notificationTrackingDoesNotShowAnEarlyPanelOrHideTheFinalWindow() {
        #expect(LemelsonResetReminderStage.tracks(remaining: 86400))
        #expect(!LemelsonResetReminderStage.tracks(remaining: 86401))
        #expect(LemelsonResetReminderStage.panelMinutes(remaining: 3601) == nil)
        #expect(LemelsonResetReminderStage.panelMinutes(remaining: 3600) == 60)
        #expect(LemelsonResetReminderStage.tracks(remaining: 300))
        #expect(LemelsonResetReminderStage.panelMinutes(remaining: 300) == 15)
    }

    @Test
    func notificationStagesAreRecordedPerCreditAndOnlyMoveForward() {
        let expiry = Date(timeIntervalSince1970: 100_000)
        var receipts: [String: Double] = ["expired": 5000]
        func claim(_ key: String, remaining: TimeInterval) -> Int? {
            LemelsonResetReminderStage.claimNotification(
                for: key, expiresAt: expiry, now: expiry.addingTimeInterval(-remaining), receipts: &receipts)
        }
        #expect(claim("codex", remaining: 86401) == nil)
        #expect(claim("codex", remaining: 86400) == 1440)
        #expect(claim("codex", remaining: 28800) == 480)
        #expect(claim("codex", remaining: 7200) == 120)
        #expect(claim("codex", remaining: 3600) == 60)
        #expect(receipts["expired"] == nil)
        #expect(claim("codex", remaining: 3595) == nil)
        #expect(claim("codex", remaining: 1800) == 30)
        #expect(claim("codex", remaining: 900) == 15)
        #expect(claim("codex", remaining: 300) == nil)
        #expect(claim("codex", remaining: 295) == nil)
        #expect(claim("claude", remaining: 900) == 15)
        #expect(claim("claude", remaining: 1800) == nil)
        #expect(claim("claude", remaining: 0) == nil)
        #expect(claim("late-claude", remaining: 300) == nil)
    }

    @Test
    func automaticRequiresAnEarlierWarningAndAnUnexpiredCredit() {
        let now = Date(timeIntervalSince1970: 10000)
        let expiry = now.addingTimeInterval(290)
        #expect(!LemelsonResetReminderStage.canApplyAutomatically(
            firstShown: now, expiresAt: expiry, availableCredits: 1, now: now))
        #expect(LemelsonResetReminderStage.canApplyAutomatically(
            firstShown: now.addingTimeInterval(-60), expiresAt: expiry, availableCredits: 1, now: now))
        #expect(LemelsonResetReminderStage.canApplyAutomatically(
            firstShown: now.addingTimeInterval(-60), expiresAt: now.addingTimeInterval(300),
            availableCredits: 1, now: now))
        #expect(!LemelsonResetReminderStage.canApplyAutomatically(
            firstShown: now.addingTimeInterval(-60), expiresAt: now.addingTimeInterval(301),
            availableCredits: 1, now: now))
        #expect(!LemelsonResetReminderStage.canApplyAutomatically(
            firstShown: now.addingTimeInterval(-59), expiresAt: expiry, availableCredits: 1, now: now))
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
        #expect(inventory.matchingCredit(selected, workspaceID: " Workspace ", now: now)?.id == "rpc-credit")
        #expect(inventory.matchingCredit(selected, workspaceID: "other-workspace", now: now) == nil)
        #expect(inventory.matchingCredit(selected, workspaceID: "workspace", now: expiry) == nil)
        let fractional = CodexExactResetCredit(
            id: expected.id, expiresAt: expiry.addingTimeInterval(0.125), inventoryIDs: [expected.id])
        #expect(inventory.matchingCredit(fractional, workspaceID: "workspace", now: now)?.id == "rpc-credit")
        #expect(inventory.matchingCredit(fractional, workspaceID: "workspace", now: expiry) == nil)
    }

    @Test
    func warningsRearmAfterAnInventoryChangeOrMissingSnapshot() {
        var warning = LemelsonResetWarning<String>()
        let now = Date()
        warning.update("first")
        warning.firstShown = now
        warning.update("first")
        #expect(warning.firstShown == now)
        warning.update(nil)
        #expect(warning.firstShown == nil)
        warning.update("first")
        #expect(warning.firstShown == nil)
        warning.firstShown = now
        warning.update("replacement")
        #expect(warning.firstShown == nil)
    }

    @Test
    func manualCheckingCancelledAndSubmittedAreMutuallyExclusive() {
        var attempt = LemelsonResetAttempt.idle
        #expect([attempt.begin(.manual), attempt.begin(.checking)] == [true, false])
        attempt = .idle
        #expect([attempt.begin(.checking), attempt.begin(.manual), attempt.cancel(), attempt.submit()]
            == [true, false, true, false])
        attempt = .idle
        #expect([attempt.begin(.checking), attempt.submit(), attempt.submit(), attempt.cancel(), attempt.begin(.manual)]
            == [true, true, false, false, false])
    }

    @Test(arguments: [
        ("other@example.com", "workspace", true, CodexExactResetResult.changed),
        ("owner@example.com", "other-workspace", true, .changed),
        ("owner@example.com", "workspace", false, .skipped),
        ("owner@example.com", "workspace", true, .finished(.reset)),
    ])
    func requestOnlyCallsTheFakeConsumerForExactAccountAndConsent(
        _ actualEmail: String, _ workspace: String, _ consent: Bool,
        _ expectedResult: CodexExactResetResult) async throws
    {
        let now = Date(timeIntervalSince1970: 10000)
        let expiry = now.addingTimeInterval(290)
        let row = CodexRPCResetInventory.Credit(
            id: "target", resetType: "codexRateLimits", status: .available,
            grantedAt: 7000, expiresAt: expiry.timeIntervalSince1970)
        let inventory = CodexRPCResetInventory(
            accountId: workspace, rateLimitResetCredits: .init(availableCount: 1, credits: [row]))
        let selected = CodexExactResetCredit(id: row.model.id, expiresAt: expiry, inventoryIDs: [row.model.id])
        let consumer = FakeConsumer()
        let result = try await CodexExactResetRequest.run(
            expected: selected, email: "owner@example.com", workspaceID: "workspace", now: { now },
            readEmail: { actualEmail }, readInventory: { inventory },
            maySubmit: { deadline in
                #expect(deadline == expiry)
                return consent
            }, consume: { await consumer.consume($0) })
        #expect(result == expectedResult)
        #expect(await consumer.ids == (expectedResult == .finished(.reset) ? ["target"] : []))
    }

    private actor FakeConsumer {
        private(set) var ids: [String] = []

        func consume(_ id: String) -> CodexExactResetOutcome {
            self.ids.append(id)
            return .reset
        }
    }

    private static func credit(_ id: String, expiry: Date) -> CodexRateLimitResetCredit {
        CodexRateLimitResetCredit(
            id: id, resetType: "codexRateLimits", status: .available,
            grantedAt: expiry.addingTimeInterval(-3600), expiresAt: expiry,
            redeemStartedAt: nil, redeemedAt: nil, title: nil, description: nil)
    }
}
