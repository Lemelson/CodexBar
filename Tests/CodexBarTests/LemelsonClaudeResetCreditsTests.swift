import Foundation
import LemelsonUsageKit
import Testing

struct LemelsonClaudeResetCreditsTests {
    private static let now = Date(timeIntervalSince1970: 1_796_005_000)

    @MainActor
    @Test
    func `mixed full and fable resets show breakdown and next expiry`() throws {
        let day: Double = 86400
        let account = try Self.decodeAccount([
            "uuid": "acc-1",
            "name": "Account A",
            "short": "Account A",
            "resetCredits": [
                "measuredAt": Self.now.timeIntervalSince1970,
                "credits": [
                    ["kind": "fable", "expiresAt": Self.now.timeIntervalSince1970 + 99 * day],
                    ["kind": "full", "expiresAt": Self.now.timeIntervalSince1970 + 10 * day + 3600],
                ],
            ],
        ])

        let available = UsageClaudeFacts.availableCredits(for: account, now: Self.now)
        #expect(available.map(\.kind) == ["full", "fable"])

        let extras = UsageClaudeFacts.extras(for: account, now: Self.now)
        let extra = try #require(extras.first)
        #expect(extras.count == 1)
        #expect(extra.fact.id == "reset-credits")
        #expect(extra.fact.title == "Limit reset credits")
        #expect(extra.fact.value == "2 available")
        #expect(extra.fact.caption == "1 full · 1 Fable · next expires in 10d 1h")
        #expect(extra.fact.urgency == .normal)
        #expect(extra.detail != nil)
    }

    @MainActor
    @Test
    func `claude reset credits switch urgency under three days and under one day`() throws {
        let nowTs = Self.now.timeIntervalSince1970
        let underThreeDays = try Self.decodeAccount([
            "uuid": "acc-u3",
            "name": "Account U3",
            "short": "Account U3",
            "resetCredits": [
                "measuredAt": nowTs,
                "credits": [
                    ["kind": "full", "expiresAt": nowTs + 2 * 86400],
                    ["kind": "fable", "expiresAt": nowTs + 90 * 86400],
                ],
            ],
        ])
        let u3 = try #require(UsageClaudeFacts.extras(for: underThreeDays, now: Self.now).first)
        #expect(u3.fact.urgency == .textAlert)

        let underOneDay = try Self.decodeAccount([
            "uuid": "acc-u1",
            "name": "Account U1",
            "short": "Account U1",
            "resetCredits": [
                "measuredAt": nowTs,
                "credits": [
                    ["kind": "fable", "expiresAt": nowTs + 12 * 3600],
                ],
            ],
        ])
        let u1 = try #require(UsageClaudeFacts.extras(for: underOneDay, now: Self.now).first)
        #expect(u1.fact.urgency == .zoneAlert)
    }

    @MainActor
    @Test
    func `multiple resets with identical expiry use expires in instead of next`() throws {
        let expiry = Self.now.timeIntervalSince1970 + 99 * 86400
        let account = try Self.decodeAccount([
            "uuid": "acc-2",
            "name": "Account B",
            "short": "Account B",
            "resetCredits": [
                "measuredAt": Self.now.timeIntervalSince1970,
                "credits": [
                    ["kind": "fable", "expiresAt": expiry],
                    ["kind": "fable", "expiresAt": expiry],
                    ["kind": "fable", "expiresAt": expiry],
                ],
            ],
        ])

        let extra = try #require(UsageClaudeFacts.extras(for: account, now: Self.now).first)
        #expect(extra.fact.value == "3 available")
        #expect(extra.fact.caption == "3 Fable · expires in 99d")
    }

    @MainActor
    @Test
    func `expired credits are filtered out and empty inventory hides the row`() throws {
        let account = try Self.decodeAccount([
            "uuid": "acc-3",
            "name": "Account C",
            "short": "Account C",
            "resetCredits": [
                "measuredAt": Self.now.timeIntervalSince1970 - 3600,
                "credits": [
                    ["kind": "full", "expiresAt": Self.now.timeIntervalSince1970 - 60],
                    ["kind": "weekly"],
                ],
            ],
        ])

        let available = UsageClaudeFacts.availableCredits(for: account, now: Self.now)
        #expect(available.count == 1)
        #expect(available[0].kind == "weekly")
        #expect(available[0].expiresAt == nil)

        let extra = try #require(UsageClaudeFacts.extras(for: account, now: Self.now).first)
        #expect(extra.fact.value == "1 available")
        #expect(extra.fact.caption == "1 weekly · no expiry date")
        #expect(UsageClaudeFacts.extras(for: account, now: Self.now, showsResetCredits: false).isEmpty)

        let expiredOnly = try Self.decodeAccount([
            "uuid": "acc-4",
            "name": "Account D",
            "short": "Account D",
            "resetCredits": [
                "measuredAt": Self.now.timeIntervalSince1970 - 3600,
                "credits": [
                    ["kind": "full", "expiresAt": Self.now.timeIntervalSince1970 - 60],
                ],
            ],
        ])
        #expect(UsageClaudeFacts.extras(for: expiredOnly, now: Self.now).isEmpty)
    }

    @Test
    func `malformed resetCredits decodes leniently without breaking account`() throws {
        let account = try Self.decodeAccount([
            "uuid": "acc-5",
            "name": "Account E",
            "short": "Account E",
            "resetCredits": "unexpected-string",
        ])
        #expect(account.uuid == "acc-5")
        #expect(account.resetCredits == nil)
    }

    private static func decodeAccount(_ account: [String: Any]) throws -> UsagePanelState.Account {
        let stateJSON: [String: Any] = [
            "generatedAt": Self.now.timeIntervalSince1970,
            "accounts": [account],
        ]
        let data = try JSONSerialization.data(withJSONObject: stateJSON)
        let state = try JSONDecoder().decode(UsagePanelState.self, from: data)
        return try #require(state.accounts.first)
    }
}
