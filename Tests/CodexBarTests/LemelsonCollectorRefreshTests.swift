@testable import CodexBar
import Foundation
import LemelsonUsageKit
import Testing

struct LemelsonCollectorRefreshTests {
    @Test
    func `only writes missing from a published summary remain queued`() throws {
        let data = Data("""
        {"generatedAt":100,"accounts":[],"quotaImportedThrough":{"antigravity":102,"codex":99}}
        """.utf8)
        let state = try JSONDecoder().decode(UsagePanelState.self, from: data)
        var pending = LemelsonPendingQuotaWrites()
        pending.record(.antigravity, at: Date(timeIntervalSince1970: 101))
        pending.record(.codex, at: Date(timeIntervalSince1970: 103))
        pending.record(.codex, at: Date(timeIntervalSince1970: 100))
        pending.deferAttemptedWrites(before: Date(timeIntervalSince1970: 100))
        pending.acknowledge(state.quotaImportedThrough)
        #expect(!pending.isEmpty)
        pending.acknowledge(["codex": 103])
        #expect(pending.isEmpty)
    }

    @Test
    func `an unacknowledged write tried in the last pass waits for the schedule`() {
        var pending = LemelsonPendingQuotaWrites()
        pending.record(.codex, at: Date(timeIntervalSince1970: 100))
        pending.deferAttemptedWrites(before: Date(timeIntervalSince1970: 100))
        #expect(pending.isEmpty)
    }

    @Test(arguments: [0, 2, 75])
    func `the runner reports publication failures and lock contention separately`(exitCode: Int) async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: script) }
        try Data("exit \(exitCode)\n".utf8).write(to: script)
        let result = await LemelsonCollectorRunner.run(python: "/bin/sh", tick: script.path)
        let expected: LemelsonCollectorRunner.Outcome = switch exitCode {
        case 0: .completed
        case 75: .busy
        default: .failed
        }
        #expect(result == expected)
    }
}
