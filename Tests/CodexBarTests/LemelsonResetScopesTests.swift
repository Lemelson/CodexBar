import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct LemelsonResetScopesTests {
    @Test
    func `a replaced Codex auth file never supplies a different account token`() throws {
        let a = Self.auth(token: "synthetic-a", workspace: "workspace-a")
        let b = Self.auth(token: "synthetic-b", workspace: "workspace-b")
        let account = Self.account(workspace: "workspace-a", auth: a)
        let scope = LemelsonCodexResetScope(account: account, home: "/synthetic/home-a")

        let credentials = try #require(scope.credentials { url in
            #expect(url.path == "/synthetic/home-a/auth.json")
            return a
        })
        #expect(credentials.token == "synthetic-a")
        #expect(credentials.accountID == "workspace-a")
        #expect(scope.credentials { _ in b } == nil)
        #expect(scope.credentials { _ in throw CocoaError(.fileNoSuchFile) } == nil)

        let otherAccount = Self.account(workspace: "workspace-a", auth: b)
        let wrongWorkspace = LemelsonCodexResetScope(account: otherAccount, home: "/synthetic/home-b")
        #expect(wrongWorkspace.credentials { _ in b } == nil)
        let sameWorkspace = Self.auth(token: "synthetic-b", workspace: "workspace-a", owner: "other@example.test")
        let shared = LemelsonCodexResetScope(
            account: Self.account(workspace: "workspace-a", auth: sameWorkspace), home: "/synthetic/home-b")
        #expect(shared.credentials { _ in sameWorkspace } == nil)
    }

    @Test
    func `workspace selection is exact and shared email is ambiguous`() {
        let a = Self.account(workspace: "workspace-a", auth: Self.auth(token: "synthetic-a", workspace: "workspace-a"))
        let b = Self.account(workspace: "workspace-b", auth: Self.auth(token: "synthetic-b", workspace: "workspace-b"))
        let owner = "fixture@example.test"
        #expect(LemelsonCodexResetScope.account(for: "WORKSPACE-B", ownerEmail: owner, in: [a, b]) == b)
        #expect(LemelsonCodexResetScope.account(for: owner, ownerEmail: owner, in: [a, b]) == nil)
        #expect(LemelsonCodexResetScope.account(for: "missing", ownerEmail: owner, in: [a, b]) == nil)
        #expect(LemelsonCodexResetScope.account(for: "workspace-a", ownerEmail: "other@example.test", in: [a]) == nil)
        let hash = CodexAuthFingerprint.fingerprint(data: Data(owner.utf8)).prefix(12)
        #expect(LemelsonCodexResetScope.account(for: "email-hash:" + hash, ownerEmail: owner, in: [a]) == a)
    }

    @Test
    func `Claude selects only the requested profile and only verified active cookies`() throws {
        let fm = FileManager.default
        let support = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: support) }
        let switcher = support.appendingPathComponent("ClaudeSwitcher")
        let claude = support.appendingPathComponent("Claude")
        let savedA = switcher.appendingPathComponent("profiles/profile-a")
        let savedB = switcher.appendingPathComponent("profiles/profile-b")
        for directory in [claude, savedA, savedB] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: directory.appendingPathComponent("Cookies"))
        }
        let accounts = """
        {"activeId":"profile-a","accounts":[
          {"id":"profile-a","accountUuid":"synthetic-a","useHapp":false},
          {"id":"profile-b","accountUuid":"synthetic-b","useHapp":true}
        ]}
        """
        try Data(accounts.utf8).write(to: switcher.appendingPathComponent("accounts.json"))
        let config = claude.appendingPathComponent("config.json")
        try Data(#"{"lastKnownAccountUuid":"synthetic-a"}"#.utf8).write(to: config)
        let a = LemelsonClaudeResetScope(accountID: "synthetic-a", support: support)
        let b = LemelsonClaudeResetScope(accountID: "synthetic-b", support: support)
        #expect(a.target()?.cookies.path == claude.appendingPathComponent("Cookies").path)
        #expect(a.target()?.vpn == "off")
        #expect(b.target()?.cookies.path == savedB.appendingPathComponent("Cookies").path)
        #expect(b.target()?.vpn == "on")

        try Data(#"{"lastKnownAccountUuid":"synthetic-b"}"#.utf8).write(to: config)
        #expect(a.target()?.cookies.path == savedA.appendingPathComponent("Cookies").path)
        #expect(b.target()?.cookies.path == savedB.appendingPathComponent("Cookies").path)
        try fm.removeItem(at: savedA.appendingPathComponent("Cookies"))
        #expect(a.target() == nil)
    }

    private static func auth(token: String, workspace: String, owner: String = "fixture@example.test") -> Data {
        let claims = Data(#"{"email":"\#(owner)"}"#.utf8).base64EncodedString()
        return Data("""
        {"tokens":{"access_token":"\(token)","refresh_token":"synthetic-refresh",
        "account_id":"\(workspace)","id_token":"header.\(claims).signature"}}
        """.utf8)
    }

    private static func account(workspace: String, auth: Data) -> CodexVisibleAccount {
        CodexVisibleAccount(
            id: workspace,
            email: "fixture@example.test",
            workspaceAccountID: workspace,
            authFingerprint: CodexAuthFingerprint.fingerprint(data: auth),
            storedAccountID: nil,
            selectionSource: .liveSystem,
            isActive: true,
            isLive: true,
            canReauthenticate: true,
            canRemove: false)
    }
}
