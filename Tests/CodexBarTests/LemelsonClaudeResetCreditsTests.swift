import AppKit
@testable import CodexBar
@testable import CodexBarCore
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

    @Test
    func `menu bar alert uses dot under two days and adds compact red timer under one day`() {
        #expect(UsageResetBannerAlert.menuBarState(soonestRemaining: nil) == .none)
        #expect(UsageResetBannerAlert.menuBarState(soonestRemaining: 0) == .none)
        #expect(UsageResetBannerAlert.menuBarState(soonestRemaining: 48 * 3600 + 1) == .none)
        #expect(UsageResetBannerAlert.menuBarState(soonestRemaining: 47 * 3600) == .dot)
        #expect(UsageResetBannerAlert.menuBarState(soonestRemaining: 24 * 3600) == .dot)
        #expect(UsageResetBannerAlert.menuBarState(soonestRemaining: 24 * 3600 - 1) == .dotAndTimer("23h"))
        #expect(UsageResetBannerAlert.menuBarState(soonestRemaining: 11 * 3600 + 59 * 60) == .dotAndTimer("11h"))
        #expect(UsageResetBannerAlert.menuBarState(soonestRemaining: 2 * 3600 + 15 * 60) == .dotAndTimer("2h"))
        #expect(UsageResetBannerAlert.menuBarState(soonestRemaining: 45 * 60) == .dotAndTimer("45m"))
        #expect(UsageResetBannerAlert.menuBarState(soonestRemaining: 20) == .dotAndTimer("1m"))
    }

    @Test
    func `provider switcher B4 urgency uses text under two days and wash under one day`() {
        #expect(UsageResetBannerAlert.tabUrgency(soonestRemaining: nil) == .normal)
        #expect(UsageResetBannerAlert.tabUrgency(soonestRemaining: 48 * 3600 + 1) == .normal)
        #expect(UsageResetBannerAlert.tabUrgency(soonestRemaining: 47 * 3600) == .textAlert)
        #expect(UsageResetBannerAlert.tabUrgency(soonestRemaining: 24 * 3600) == .textAlert)
        #expect(UsageResetBannerAlert.tabUrgency(soonestRemaining: 23 * 3600 + 59 * 60) == .zoneAlert)
    }

    @Test
    func `expiringCredits combines Claude and live Codex resets within 48h soonest first`() throws {
        let nowTs = Self.now.timeIntervalSince1970
        let stateJSON: [String: Any] = [
            "generatedAt": nowTs,
            "accounts": [
                [
                    "uuid": "claude-1",
                    "name": "Account A",
                    "short": "Account A",
                    "resetCredits": [
                        "measuredAt": nowTs,
                        "credits": [
                            ["kind": "full", "expiresAt": nowTs + 30 * 3600],
                            ["kind": "fable", "expiresAt": nowTs + 90 * 86400],
                        ],
                    ],
                ],
            ],
            "codex": [
                "uuid": "codex-root",
                "name": "Codex",
                "short": "Codex",
                "beta": true,
                "accounts": [
                    [
                        "uuid": "codex-1",
                        "name": "Account B",
                        "short": "Account B",
                        "active": true,
                        "beta": true,
                        "credits": [
                            "remaining": 100.0,
                            "resetCredits": [nowTs + 10 * 3600, nowTs + 100 * 3600],
                            "updatedAt": nowTs,
                        ],
                    ],
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: stateJSON)
        let state = try JSONDecoder().decode(UsagePanelState.self, from: data)

        let all = UsageResetBannerAlert.expiringCredits(state: state, now: Self.now)
        #expect(all.count == 2)
        #expect(all.map(\.provider) == ["Codex", "Claude"])
        #expect(all.map(\.accountName) == ["Account B", "Account A"])
        #expect(UsageResetBannerAlert.menuBarState(soonestRemaining: all.first?.remaining) == .dotAndTimer("10h"))

        let claudeOnly = UsageResetBannerAlert.expiringCredits(
            state: state, showsClaude: true, showsCodex: false, now: Self.now)
        #expect(claudeOnly.count == 1)
        #expect(UsageResetBannerAlert.tabUrgency(soonestRemaining: claudeOnly.first?.remaining) == .textAlert)
    }

    @MainActor
    @Test
    func `provider switcher B4 shows red dots and wash on unselected critical tabs`() {
        let switcher = ProviderSwitcherView(
            providers: [.codex, .claude, .antigravity],
            selected: .provider(UsageProvider.claude.instanceID),
            includesOverview: true,
            width: 320,
            showsIcons: true,
            iconProvider: { _ in NSImage(size: NSSize(width: 16, height: 16)) },
            weeklyRemainingProvider: { _ in 50 },
            resetAlertProvider: { instanceID in
                switch instanceID.firstPartyProvider {
                case .codex: .zoneAlert
                case .claude: .textAlert
                default: .normal
                }
            },
            onSelect: { _ in })

        // Tabs: [Overview, Codex, Claude, Antigravity]
        #expect(switcher._test_alertDotVisibility() == [false, true, true, false])
        // Codex is unselected .zoneAlert -> red wash; Claude is selected -> purple (not red wash).
        #expect(switcher._test_buttonBackgroundHasRedWash() == [false, true, false, false])

        // Select Codex: purple takes over Codex's fill, red dot stays; Claude is unselected .textAlert (no wash).
        switcher.updateSelection(.provider(UsageProvider.codex.instanceID))
        #expect(switcher._test_alertDotVisibility() == [false, true, true, false])
        #expect(switcher._test_buttonBackgroundHasRedWash() == [false, false, false, false])
    }

    @MainActor
    @Test
    func `menu bar alert image renders non-template dot and wider timer image`() {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let dotOnly = StatusItemController.lemelsonMenuBarAlertImage(
            text: "$683",
            timerText: nil,
            font: font,
            stale: false,
            isDark: true,
            highlighted: false)
        let withTimer = StatusItemController.lemelsonMenuBarAlertImage(
            text: "$683",
            timerText: "↺11h",
            font: font,
            stale: false,
            isDark: true,
            highlighted: false)
        #expect(!dotOnly.isTemplate)
        #expect(!withTimer.isTemplate)
        #expect(dotOnly.size.width > 0)
        #expect(withTimer.size.width > dotOnly.size.width + 20)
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
