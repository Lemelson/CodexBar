import Testing
@testable import LemelsonUsageKit

@MainActor
struct UsageResetConfirmationTests {
    @Test(arguments: [UsageResetOutcome.success, .failure("Sign in again"), .unconfirmed])
    func `two steps gate one redemption and publish its result`(outcome: UsageResetOutcome) async throws {
        let gate = UsageResetConfirmation.Gate()
        let state = UsageResetConfirmation(gate: gate)
        let calls = Calls()
        let redeem: @Sendable (UsageResetKind) async -> UsageResetOutcome = { kind in
            await calls.record(kind)
            return outcome
        }
        var result: UsageResetOutcome?
        state.arm(.fable)
        #expect(state.phase == .ready)
        state.setActive(true)
        state.arm(.fable)
        guard case let .armed(first) = state.phase else { Issue.record("Expected first confirmation"); return }
        #expect(await calls.kinds.isEmpty)
        state.cancel()
        #expect(state.phase == .ready)
        let cancelled = state.confirm(first, redeem: redeem, render: {}, onCompletion: { _ in })
        #expect(cancelled == nil)
        state.arm(.weekly)
        guard case let .armed(second) = state.phase else { Issue.record("Expected second confirmation"); return }
        state.setActive(false)
        #expect(state.phase == .ready)
        state.setActive(true)
        state.arm(.full)
        guard case let .armed(third) = state.phase else { Issue.record("Expected third confirmation"); return }
        let stale = state.confirm(second, redeem: redeem, render: {}, onCompletion: { _ in })
        #expect(stale == nil)
        let confirmed = state.confirm(third, redeem: redeem, render: {}, onCompletion: { result = $0 })
        let task = try #require(confirmed)
        #expect(state.phase == .resetting)
        let duplicate = state.confirm(third, redeem: redeem, render: {}, onCompletion: { _ in })
        #expect(duplicate == nil)
        let another = UsageResetConfirmation(gate: gate)
        another.setActive(true)
        another.arm(.codex)
        #expect(another.phase == .ready)
        await task.value
        #expect(await calls.kinds == [.full])
        #expect(result == outcome)
        #expect(state.phase == .finished(outcome))
    }

    @Test
    func `completion renders while hidden and unconfirmed persists until fresher reading arrives`() async throws {
        let gate = UsageResetConfirmation.Gate()
        let first = UsageResetConfirmation(gate: gate, ledgerKey: "codex:acc-1", measuredAt: 1000)
        first.setActive(true)
        first.arm(.codex)
        guard case let .armed(arm) = first.phase else { Issue.record("Expected armed"); return }
        var renders = 0
        let confirmed = first.confirm(
            arm,
            redeem: { _ in .unconfirmed },
            render: { renders += 1 },
            onCompletion: { _ in })
        let task = try #require(confirmed)
        // Hide panel while in flight; completion must still render so reopening never stays on "Resetting…".
        first.setActive(false)
        await task.value
        #expect(renders == 2)
        #expect(first.phase == .finished(.unconfirmed))

        // Rebuilt view with the same measuredAt stays locked on unconfirmed and blocks re-arming.
        let rebuiltSame = UsageResetConfirmation(gate: gate, ledgerKey: "codex:acc-1", measuredAt: 1000)
        #expect(rebuiltSame.phase == .finished(.unconfirmed))
        rebuiltSame.setActive(true)
        rebuiltSame.arm(.codex)
        #expect(rebuiltSame.phase == .finished(.unconfirmed))

        // Once fresher collector/live data arrives, the unconfirmed lock clears cleanly.
        let rebuiltFresh = UsageResetConfirmation(gate: gate, ledgerKey: "codex:acc-1", measuredAt: 1060)
        #expect(rebuiltFresh.phase == .ready)
    }

    private actor Calls {
        var kinds: [UsageResetKind] = []
        func record(_ kind: UsageResetKind) { self.kinds.append(kind) }
    }
}
