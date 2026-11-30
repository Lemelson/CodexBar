import CodexBarCore
import CryptoKit
import Foundation
import LemelsonUsageKit

struct LemelsonCodexResetScope: Sendable {
    let account: CodexVisibleAccount
    let home: String

    static func account(
        for summaryKey: String,
        ownerEmail: String,
        in accounts: [CodexVisibleAccount]) -> CodexVisibleAccount?
    {
        guard let owner = CodexIdentityResolver.normalizeEmail(ownerEmail) else { return nil }
        let key = summaryKey.lowercased()
        // The collector uses a SHA-256 prefix when it only knows the email.
        let digest = SHA256.hash(data: Data(owner.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let emailKey = key == owner || key == "email-hash:" + digest
        let matches = accounts.filter {
            CodexIdentityResolver.normalizeEmail($0.email) == owner
                && (emailKey || ManagedCodexAccount.normalizeWorkspaceAccountID($0.workspaceAccountID) == key)
        }
        return matches.count == 1 ? matches.first : nil
    }

    func credentials(
        requireUnexpiredToken: Bool = true,
        requireNativeWorkspace: Bool = false,
        requireMatchingFingerprint: Bool = true,
        read: (URL) throws -> Data = { try CodexCredentialFileAccess.read(at: $0) })
        -> (token: String, accountID: String?)?
    {
        guard let data = try? read(CodexAuthFingerprint.authFileURL(homePath: self.home)),
              !requireMatchingFingerprint || self.matchesFingerprint(data),
              let credentials = try? CodexOAuthCredentialsStore.parse(data: data),
              !credentials.isAPIKey, !credentials.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !requireUnexpiredToken || credentials.expiresAt.map({ $0 > Date() }) != false
        else { return nil }
        let workspace = ManagedCodexAccount.normalizeWorkspaceAccountID(self.account.workspaceAccountID)
        let native = ManagedCodexAccount.normalizeWorkspaceAccountID(credentials.accountId)
        guard let email = CodexIdentityResolver.normalizeEmail(self.account.email),
              credentials.nativeOwnerEmail == email
        else { return nil }
        if native != workspace {
            // An explicitly selected managed workspace can differ from the owner's native default.
            guard !requireNativeWorkspace, case .managedAccount = self.account.selectionSource,
                  workspace != nil, native != nil
            else { return nil }
        }
        return (credentials.accessToken, workspace)
    }

    private func matchesFingerprint(_ data: Data) -> Bool {
        guard let fingerprint = self.account.authFingerprint else { return false }
        return CodexAuthFingerprint.fingerprint(data: data) == fingerprint
    }

    func redeem() async -> UsageResetOutcome {
        guard let credentials = self.credentials() else { return .failure("Sign in to this account to reset") }
        do {
            try await CodexOAuthUsageFetcher.redeemRateLimitResetCredit(
                accessToken: credentials.token,
                accountId: credentials.accountID,
                env: ["CODEX_HOME": self.home])
            return .success
        } catch let error as CodexResetRedemptionError {
            switch error {
            case .unconfirmed: return .unconfirmed
            case .noCredit: return .failure("No reset credit is available")
            case .rejected(401), .rejected(403), .invalidCredentials:
                return .failure("Sign in to this account to reset")
            case .rejected(429): return .failure("Slow down and try again later")
            case .invalidEndpoint: return .failure("The configured Codex endpoint is invalid")
            case .inventoryUnavailable: return .failure("Could not check credits")
            case let .rejected(status): return .failure("Codex returned HTTP \(status)")
            }
        } catch {
            return .failure("Could not reset this account")
        }
    }
}

struct LemelsonClaudeResetScope: Sendable {
    let accountID: String
    let support: URL

    struct Profile: Decodable, Sendable {
        let id: String
        let accountUuid: String?
        let useHapp: Bool?
    }

    private struct Accounts: Decodable {
        let accounts: [Profile]
        let activeId: String?
    }

    private struct LiveConfig: Decodable {
        let lastKnownAccountUuid: String?
    }

    struct Target: Sendable {
        let cookies: URL
        let profileID: String
        let vpn: String
    }

    var switcher: URL {
        self.support.appendingPathComponent("ClaudeSwitcher", isDirectory: true)
    }

    var helper: URL {
        self.switcher.appendingPathComponent("usage/bin/claude-limits-helper")
    }

    func target() -> Target? {
        let profilesURL = self.switcher.appendingPathComponent("accounts.json")
        guard let data = try? Data(contentsOf: profilesURL),
              let store = try? JSONDecoder().decode(Accounts.self, from: data)
        else { return nil }
        let matches = store.accounts.filter { $0.accountUuid == self.accountID }
        guard matches.count == 1, let profile = matches.first,
              !profile.id.isEmpty, profile.id != ".", profile.id != "..", !profile.id.contains("/")
        else { return nil }
        let claude = self.support.appendingPathComponent("Claude", isDirectory: true)
        let live = claude.appendingPathComponent("Cookies")
        let liveID = (try? Data(contentsOf: claude.appendingPathComponent("config.json")))
            .flatMap { try? JSONDecoder().decode(LiveConfig.self, from: $0) }?.lastKnownAccountUuid
        let saved = self.switcher.appendingPathComponent("profiles")
            .appendingPathComponent(profile.id, isDirectory: true).appendingPathComponent("Cookies")
        let cookies = store.activeId == profile.id && liveID == self.accountID
            && FileManager.default.fileExists(atPath: live.path) ? live : saved
        guard FileManager.default.isReadableFile(atPath: cookies.path) else { return nil }
        return Target(cookies: cookies, profileID: profile.id, vpn: profile.useHapp == true ? "on" : "off")
    }

    func redeem(kind: UsageResetKind, profileID: String, vpn: String) async -> UsageResetOutcome {
        guard kind != .codex, let target = self.target(), target.profileID == profileID, target.vpn == vpn else {
            return .failure("The account changed. Reopen the menu")
        }
        let status = await LemelsonClaudeResetProcess.run(self.helper, arguments: [
            "redeem", "--cookies", target.cookies.path, "--vpn", vpn, "--kind", kind.rawValue,
            "--account", self.accountID, "--confirm-redeem",
        ])
        switch status {
        case "reset": return .success
        case "unconfirmed", "timeout": return .unconfirmed
        case "timeout_before_post": return .failure("Timed out before sending reset")
        case "vpn_mismatch": return .failure(Self.vpnNote(vpn))
        case "account_changed": return .failure("The account changed. Reopen the menu")
        case "requires_limit": return .failure("This credit can only be used at 100%")
        case "no_credit": return .failure("No reset of this type is available")
        case "rate_limited": return .failure("Slow down and try again later")
        case "no_session_cookie", "no_org", "auth_rejected": return .failure("Sign in to this account to reset")
        case "keychain_denied": return .failure("Claude Safe Storage is unavailable")
        default: return .failure("Claude could not reset this limit")
        }
    }

    static func vpnNote(_ vpn: String) -> String {
        vpn == "on" ? "Connect VPN to reset this account" : "Disconnect VPN to reset this account"
    }
}

private enum LemelsonClaudeResetProcess {
    private final class Box: @unchecked Sendable {
        let process = Process()
    }

    private struct Reply: Decodable {
        let ok: Bool
        let reset: Bool?
        let status: String
    }

    static func run(_ helper: URL, arguments: [String]) async -> String {
        guard !TestProcessSafety.isRunning else { return "unavailable" }
        let box = Box()
        let output = Pipe()
        let errPipe = Pipe()
        box.process.executableURL = helper
        box.process.arguments = arguments
        box.process.standardOutput = output
        box.process.standardError = errPipe
        return await withCheckedContinuation { continuation in
            box.process.terminationHandler = { process in
                guard process.terminationReason == .exit else {
                    let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    continuation.resume(returning: errText.contains("POSTING") ? "timeout" : "timeout_before_post")
                    return
                }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
                    let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    continuation.resume(returning: errText.contains("POSTING") ? "unconfirmed" : "unavailable")
                    return
                }
                let status = reply.ok && reply.reset == true && process.terminationStatus == 0
                    ? "reset" : (reply.status == "reset" ? "unconfirmed" : reply.status)
                continuation.resume(returning: status)
            }
            do {
                try box.process.run()
            } catch {
                box.process.terminationHandler = nil
                continuation.resume(returning: "unavailable")
                return
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 40) {
                if box.process.isRunning { box.process.terminate() }
            }
        }
    }
}

extension StatusItemController {
    func lemelsonCodexResetScope(for account: CodexVisibleAccount) -> LemelsonCodexResetScope? {
        let snapshot = self.settings.codexAccountReconciliationSnapshot
        let path = switch account.selectionSource {
        case .liveSystem: snapshot.liveSystemAccount?.codexHomePath
        case let .managedAccount(id): snapshot.storedAccounts.first { $0.id == id }?.managedHomePath
        case let .profileHome(path): snapshot.configuredProfileHomePath(path: path)
        }
        guard let home = CodexHomeScope.normalizedHomePath(path) else { return nil }
        return LemelsonCodexResetScope(account: account, home: home)
    }

    func lemelsonCodexResetActions(for summary: UsagePanelState.Account, name: String) -> UsageResetActions {
        let accounts = self.store.codexVisibleAccountProjectionWithCurrentManagedAuth().visibleAccounts
        guard let account = LemelsonCodexResetScope.account(
            for: summary.uuid, ownerEmail: summary.name, in: accounts),
            let scope = self.lemelsonCodexResetScope(for: account), scope.credentials() != nil
        else { return .unavailable("Sign in to this account to reset") }
        let accountID = account.id
        return .available(account: name, redeem: { @MainActor [weak self] kind in
            guard kind == .codex else { return .failure("Wrong reset type") }
            guard let self, self.resetReminders.beginManual() else {
                return .failure("A reset is already in progress")
            }
            let outcome = await scope.redeem()
            self.resetReminders.endManual(account, outcome: outcome)
            return outcome
        }, onCompletion: { [weak self] outcome in
            guard outcome == .success || outcome == .unconfirmed else { return }
            Task { @MainActor in
                await self?.lemelsonRefreshCodexAfterReset(accountID: accountID)
            }
        })
    }

    func lemelsonRefreshCodexAfterReset(accountID: String) async {
        self.lemelsonRefreshAfterReset(["--switch", "--provider", "codex"])
        await ProviderInteractionContext.$current.withValue(.background) {
            await self.store.refreshProvider(.codex, codexAccountIDs: [accountID])
        }
        self.lemelsonRefreshAfterReset(["--switch", "--provider", "codex"])
    }

    func lemelsonClaudeResetActions(
        for account: UsagePanelState.Account, state: UsagePanelState, displayName: String) -> UsageResetActions
    {
        let summaryVPN = account.needsVPN ? "on" : "off"
        let seenVPN = state.vpnState ?? state.vpnUp.map { $0 ? "on" : "off" }
        if account.isPausedByVPN || seenVPN != summaryVPN {
            return .unavailable(LemelsonClaudeResetScope.vpnNote(summaryVPN))
        }
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support")
        let scope = LemelsonClaudeResetScope(accountID: account.uuid, support: support)
        guard let target = scope.target() else { return .unavailable("Sign in to this account to reset") }
        guard target.vpn == seenVPN else { return .unavailable(LemelsonClaudeResetScope.vpnNote(target.vpn)) }
        guard FileManager.default.isExecutableFile(atPath: scope.helper.path) else {
            return .unavailable("Claude reset helper is unavailable")
        }
        return .available(account: displayName, redeem: { kind in
            await scope.redeem(kind: kind, profileID: target.profileID, vpn: target.vpn)
        }, onCompletion: { [weak self] outcome in
            guard outcome == .success || outcome == .unconfirmed else { return }
            self?.lemelsonRefreshAfterReset(["--force", "--account", scope.accountID], collector: state.collector)
        })
    }

    private func lemelsonRefreshAfterReset(_ arguments: [String], collector config: UsagePanelState.Collector? = nil) {
        guard let collector = config ?? UsagePanelStore.load()?.collector,
              collector.tick.hasSuffix("/usage/tick.py"),
              FileManager.default.fileExists(atPath: collector.tick),
              FileManager.default.isExecutableFile(atPath: collector.python)
        else { return }
        Task.detached(priority: .userInitiated) {
            let outcome = await LemelsonCollectorRunner.run(
                python: collector.python, tick: collector.tick, arguments: arguments, timeout: 110)
            if outcome == .busy {
                _ = await LemelsonCollectorRunner.run(
                    python: collector.python, tick: collector.tick, arguments: arguments, timeout: 110)
            }
        }
    }
}
