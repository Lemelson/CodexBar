import AppKit
import CodexBarCore
import CryptoKit
import Foundation
import LemelsonUsageKit
import SwiftUI

enum LemelsonResetReminderStage {
    static let automaticWindow: TimeInterval = 300
    static let minimumWarning: TimeInterval = 60
    private static let maximumLeadMinutes = 24 * 60
    private static let thresholds = [15, 30, 60, 2 * 60, 8 * 60, maximumLeadMinutes]

    static func tracks(remaining: TimeInterval) -> Bool {
        remaining > 0 && remaining <= Double(self.maximumLeadMinutes * 60)
    }

    static func panelMinutes(remaining: TimeInterval) -> Int? {
        guard remaining > 0 else { return nil }
        return self.thresholds.first { $0 <= 60 && remaining <= Double($0 * 60) }
    }

    static func notificationMinutes(remaining: TimeInterval) -> Int? {
        guard remaining > self.automaticWindow else { return nil }
        return self.thresholds.first { remaining <= Double($0 * 60) }
    }

    static func claimNotification(
        for creditKey: String, expiresAt: Date, now: Date, receipts: inout [String: Double]) -> Int?
    {
        guard let stage = self.notificationMinutes(remaining: expiresAt.timeIntervalSince(now)) else { return nil }
        let expiry = expiresAt.timeIntervalSince1970
        let prefix = "\(creditKey):\(expiry):"
        guard !self.thresholds.contains(where: { $0 <= stage && receipts[prefix + String($0)] != nil }) else {
            return nil
        }
        receipts = receipts.filter { $0.value > now.timeIntervalSince1970 }
        receipts[prefix + String(stage)] = expiry
        return stage
    }

    static func canApplyAutomatically(
        firstShown: Date, expiresAt: Date, availableCredits: Int, now: Date) -> Bool
    {
        let remaining = expiresAt.timeIntervalSince(now)
        return availableCredits == 1 && remaining > 0 && remaining <= self.automaticWindow
            && expiresAt.timeIntervalSince(firstShown) > self.automaticWindow
            && now.timeIntervalSince(firstShown) >= self.minimumWarning
    }
}

enum LemelsonResetAttempt: Equatable {
    case idle, manual, checking, cancelled, submitted

    mutating func begin(_ attempt: Self) -> Bool {
        guard self == .idle, attempt == .manual || attempt == .checking else { return false }
        self = attempt
        return true
    }

    mutating func cancel() -> Bool {
        guard self == .checking else { return false }
        self = .cancelled
        return true
    }

    mutating func submit() -> Bool {
        guard self == .checking else { return false }
        self = .submitted
        return true
    }
}

struct LemelsonResetWarning<Offer: Equatable> {
    private(set) var offer: Offer?
    var firstShown: Date?

    mutating func update(_ candidate: Offer?) {
        if self.offer != candidate { self.firstShown = nil }
        self.offer = candidate
    }
}

@MainActor
final class LemelsonResetReminders {
    static let enabledKey = "lemelsonResetRemindersEnabled"
    static let automaticKey = "lemelsonAutomaticCodexResetEnabled"
    private static let suppressionKey = "lemelsonResetReminderSuppression"
    private static let notificationReceiptsKey = "lemelsonResetReminderNotificationReceipts"

    struct CodexOffer: Equatable {
        let account: CodexVisibleAccount
        let credit: CodexExactResetCredit

        var key: String {
            LemelsonResetReminders.codexKey(self.account)
        }

        var creditKey: String {
            self.key + ":" + self.credit.id
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.account.id == rhs.account.id && lhs.account.authFingerprint == rhs.account.authFingerprint
                && lhs.key == rhs.key && lhs.credit == rhs.credit
        }
    }

    struct ClaudeOffer: Equatable {
        let key: String
        let accountName: String
        let kind: String
        let expiresAt: Date
    }

    private var codex = LemelsonResetWarning<CodexOffer>()
    private var claude: ClaudeOffer?
    private var applying: CodexOffer?
    private var attempt: LemelsonResetAttempt = .idle
    private var retry: (offer: CodexOffer, after: Date)?
    private var panel: NSPanel?
    private var rendered: [String] = []

    var enabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    private var automaticEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.automaticKey)
    }

    func beginManual() -> Bool {
        self.attempt.begin(.manual)
    }

    func endManual(_ account: CodexVisibleAccount, outcome: UsageResetOutcome) {
        self.attempt = .idle
        guard outcome == .success || outcome == .unconfirmed else { return }
        let key = Self.codexKey(account)
        self.suppress(key, until: Date().addingTimeInterval(3600))
        if self.codex.offer?.key == key { self.codex.update(nil) }
    }

    func update(controller: StatusItemController, now: Date) {
        guard self.enabled else {
            _ = self.attempt.cancel()
            self.codex.update(nil)
            self.claude = nil
            self.hidePanel()
            return
        }

        if self.attempt == .idle {
            let candidate = controller.codexResetReminderOffer(now: now)
            self.codex.update(candidate.flatMap { self.canUse($0, now: now) ? $0 : nil })
        }
        let claudeOffers = controller.claudeResetReminderOffers(now: now)
            .filter { !self.isSuppressed($0.key, now: now) }
        self.claude = claudeOffers.first
        self.postExpiryNotifications(controller: controller, claudeOffers: claudeOffers, now: now)
        self.render(controller: controller, now: now)

        guard self.attempt == .idle, let offer = self.codex.offer, self.panel?.isVisible == true,
              LemelsonResetReminderStage.panelMinutes(remaining: offer.credit.expiresAt.timeIntervalSince(now)) != nil
        else { return }
        guard self.automaticEnabled else {
            self.codex.firstShown = nil
            return
        }
        guard let firstShown = self.codex.firstShown else {
            self.codex.firstShown = now
            return
        }
        if LemelsonResetReminderStage.canApplyAutomatically(
            firstShown: firstShown, expiresAt: offer.credit.expiresAt,
            availableCredits: offer.credit.inventoryIDs.count, now: now)
        {
            self.apply(offer, automatically: true, controller: controller)
        }
    }

    private func apply(_ offer: CodexOffer, automatically: Bool, controller: StatusItemController) {
        let now = Date()
        guard self.enabled, self.codex.offer == offer, now < offer.credit.expiresAt, self.canUse(offer, now: now)
        else { return }
        if let retry, retry.offer == offer, retry.after > now { return }
        guard self.attempt.begin(.checking) else { return }
        guard let workspaceID = ManagedCodexAccount.normalizeWorkspaceAccountID(offer.account.workspaceAccountID),
              let scope = controller.currentResetReminderScope(for: offer.account, requireOriginalFingerprint: true)
        else {
            self.attempt = .idle
            self.scheduleRetry(for: offer, message: "Could not verify the active Codex login. Check Usage.")
            return
        }

        self.applying = offer
        self.render(controller: controller, now: now)

        var environment = ProcessInfo.processInfo.environment
        environment["CODEX_HOME"] = scope.home
        environment.removeValue(forKey: "OPENAI_API_KEY")
        environment.removeValue(forKey: "CODEX_API_KEY")
        let fetcher = UsageFetcher(environment: environment)
        Task { @MainActor [weak self, weak controller] in
            guard let self, let controller else { return }
            defer {
                self.applying = nil
                self.attempt = .idle
                self.update(controller: controller, now: Date())
            }
            let result: CodexExactResetResult
            do {
                result = try await fetcher.consumeExactResetCredit(
                    offer.credit, email: scope.account.email, workspaceID: workspaceID, idempotencyKey: UUID(),
                    maySubmit: { deadline in
                        let now = Date()
                        guard self.enabled, now < deadline,
                              controller.currentResetReminderScope(
                                  for: offer.account, requireOriginalFingerprint: false)?.home == scope.home,
                              !automatically || (self.automaticEnabled
                                  && offer.credit.expiresAt.timeIntervalSince(now)
                                  <= LemelsonResetReminderStage.automaticWindow),
                              self.attempt.submit()
                        else { return false }
                        self.suppress(offer.key, until: now.addingTimeInterval(3600))
                        self.codex.update(nil)
                        return true
                    })
            } catch {
                switch self.attempt {
                case .submitted:
                    self.notify("The reset could not be confirmed. Check Usage before applying another.")
                    await controller.lemelsonRefreshCodexAfterReset(accountID: offer.account.id)
                case .checking:
                    self.scheduleRetry(for: offer)
                case .idle, .manual, .cancelled:
                    break
                }
                return
            }

            switch result {
            case .finished(.reset):
                self.notify("The selected Codex reset was applied.")
                await controller.lemelsonRefreshCodexAfterReset(accountID: offer.account.id)
            case .finished(.alreadyRedeemed):
                self.notify("Codex reports that this reset was already applied.")
                await controller.lemelsonRefreshCodexAfterReset(accountID: offer.account.id)
            case .finished(.noCredit), .finished(.nothingToReset):
                self.notify("The selected credit or its eligibility changed. Open Usage to review.")
                await controller.lemelsonRefreshCodexAfterReset(accountID: offer.account.id)
            case .changed:
                guard self.attempt == .checking else { return }
                self.suppress(offer.creditKey, until: offer.credit.expiresAt)
                self.codex.update(nil)
                self.notify("The selected credit or its eligibility changed. Open Usage to review.")
            case .skipped:
                if self.attempt == .checking, self.enabled, !automatically || self.automaticEnabled {
                    self.scheduleRetry(for: offer)
                }
            }
        }
    }

    private func scheduleRetry(
        for offer: CodexOffer,
        message: String = "Could not verify the credit. The check can be retried before it expires.")
    {
        if self.retry?.offer != offer {
            self.notify(message)
        }
        self.retry = (offer, Date().addingTimeInterval(30))
    }

    private func canUse(_ offer: CodexOffer, now: Date) -> Bool {
        !self.isSuppressed(offer.key, now: now) && !self.isSuppressed(offer.creditKey, now: now)
    }

    private func postExpiryNotifications(
        controller: StatusItemController, claudeOffers: [ClaudeOffer], now: Date)
    {
        let codex = self.attempt == .idle ? self.codex.offer : nil
        guard codex != nil || !claudeOffers.isEmpty else { return }

        let defaults = UserDefaults.standard
        let stored = defaults.dictionary(forKey: Self.notificationReceiptsKey) as? [String: Double] ?? [:]
        var receipts = stored
        if let codex, let stage = LemelsonResetReminderStage.claimNotification(
            for: codex.creditKey, expiresAt: codex.credit.expiresAt, now: now, receipts: &receipts)
        {
            let name = controller.resetReminderName(codex.account.displayName)
            self.postExpiryNotification(
                .codex, title: "Codex reset credit", name: name, stage: stage, expiresAt: codex.credit.expiresAt,
                isCurrent: { [weak self] in
                    guard let self, self.attempt != .cancelled else { return false }
                    return self.codex.offer == codex || self.applying == codex
                })
        }
        for offer in claudeOffers {
            guard let stage = LemelsonResetReminderStage.claimNotification(
                for: offer.key, expiresAt: offer.expiresAt, now: now, receipts: &receipts)
            else { continue }
            self.postExpiryNotification(
                .claude, title: "Claude \(offer.kind) reset", name: offer.accountName, stage: stage,
                expiresAt: offer.expiresAt, isCurrent: { [weak self, weak controller] in
                    controller?.claudeResetReminderOffers(now: Date()).contains { $0.key == offer.key } == true
                        && self?.isSuppressed(offer.key, now: Date()) == false
                })
        }
        if receipts != stored { defaults.set(receipts, forKey: Self.notificationReceiptsKey) }
    }

    private func postExpiryNotification(
        _ provider: ResetCreditNotificationProvider,
        title: String,
        name: String,
        stage: Int,
        expiresAt: Date,
        isCurrent: @escaping @MainActor () -> Bool)
    {
        let lead = stage >= 60 ? "\(stage / 60) h" : "\(stage) min"
        AppNotifications.shared.post(
            idPrefix: "reset-credit-reminder",
            title: title,
            body: "\(name) · Expires within \(lead). Open Usage for details.",
            categoryIdentifier: provider.categoryIdentifier,
            isCurrent: { [weak self] in
                self?.enabled == true
                    && LemelsonResetReminderStage
                    .notificationMinutes(remaining: expiresAt.timeIntervalSinceNow) == stage
                    && isCurrent()
            })
    }

    private func render(controller: StatusItemController, now: Date) {
        var rows: [ResetReminderRow] = []
        if let offer = self.applying, self.attempt != .cancelled {
            let submitted = self.attempt == .submitted
            rows.append(ResetReminderRow(
                id: offer.key, title: "Codex · \(controller.resetReminderName(offer.account.displayName))",
                detail: submitted ? "Applying the selected credit…" : "Checking the selected credit…",
                actionLabel: nil, action: nil, cancel: submitted ? nil : { [weak self, weak controller] in
                    guard let self, let controller, self.attempt.cancel() else { return }
                    self.cancel(offer)
                    self.render(controller: controller, now: Date())
                }))
        } else if self.applying == nil, let offer = self.codex.offer,
                  let stage = LemelsonResetReminderStage.panelMinutes(
                      remaining: offer.credit.expiresAt.timeIntervalSince(now))
        {
            let hasAutomaticWarning = self.automaticEnabled && offer.credit.inventoryIDs.count == 1
                && offer.credit.expiresAt.timeIntervalSince(self.codex.firstShown ?? now)
                > LemelsonResetReminderStage.automaticWindow
            let isWaitingToRetry = self.retry.map { $0.offer == offer && $0.after > now } == true
            let detail = if isWaitingToRetry {
                "Could not check the credit. Try again shortly."
            } else if hasAutomaticWarning {
                "Applies in the last 5 min after a warning unless canceled."
            } else {
                "Apply manually to use this credit."
            }
            rows.append(ResetReminderRow(
                id: offer.key, title: "Codex · \(controller.resetReminderName(offer.account.displayName))",
                detail: "Expires within \(stage) min. " + detail,
                actionLabel: isWaitingToRetry ? nil : "Apply now", action: { [weak self, weak controller] in
                    guard let self, let controller else { return }
                    self.apply(offer, automatically: false, controller: controller)
                }, cancel: { [weak self, weak controller] in
                    guard let self, let controller, self.codex.offer == offer else { return }
                    self.cancel(offer)
                    self.render(controller: controller, now: Date())
                }))
        }
        if let offer = self.claude,
           let stage = LemelsonResetReminderStage.panelMinutes(remaining: offer.expiresAt.timeIntervalSince(now))
        {
            rows.append(ResetReminderRow(
                id: offer.key, title: "Claude · \(offer.accountName)",
                detail: "\(offer.kind) reset expires within \(stage) min.",
                actionLabel: "Open Usage", action: {
                    guard let url = ResetCreditNotificationProvider.claude.usageURL else { return }
                    NSWorkspace.shared.open(url)
                }, cancel: { [weak self, weak controller] in
                    guard let self, let controller, self.claude == offer else { return }
                    self.suppress(offer.key, until: offer.expiresAt)
                    self.claude = nil
                    self.render(controller: controller, now: Date())
                }))
        }
        guard !rows.isEmpty else {
            self.hidePanel()
            return
        }
        let signature = rows.flatMap { [$0.id, $0.title, $0.detail] }
        guard signature != self.rendered || self.panel?.isVisible != true else { return }
        self.rendered = signature

        let panel = self.panel ?? self.makePanel()
        let content = ResetReminderHostingView(rootView: ResetReminderView(rows: rows))
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        if let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: frame.maxX - panel.frame.width - 16, y: frame.maxY - 12))
        }
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered, defer: true)
        panel.title = "Reset credits"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.panel = panel
        return panel
    }

    private func cancel(_ offer: CodexOffer) {
        self.suppress(offer.creditKey, until: offer.credit.expiresAt)
        self.codex.update(nil)
    }

    private func hidePanel() {
        self.panel?.orderOut(nil)
        self.rendered = []
    }

    private func notify(_ body: String) {
        AppNotifications.shared.post(
            idPrefix: "codex-exact-reset", title: "Codex reset credit", body: body,
            categoryIdentifier: ResetCreditNotificationProvider.codex.categoryIdentifier)
    }

    private func isSuppressed(_ key: String, now: Date) -> Bool {
        let values = UserDefaults.standard.dictionary(forKey: Self.suppressionKey) as? [String: Double] ?? [:]
        return (values[key] ?? 0) > now.timeIntervalSince1970
    }

    private func suppress(_ key: String, until: Date) {
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        var values = (defaults.dictionary(forKey: Self.suppressionKey) as? [String: Double] ?? [:])
            .filter { $0.value > now }
        values[key] = max(values[key] ?? 0, until.timeIntervalSince1970)
        defaults.set(values, forKey: Self.suppressionKey)
    }

    private nonisolated static func codexKey(_ account: CodexVisibleAccount) -> String {
        let identity = ManagedCodexAccount.normalizeWorkspaceAccountID(account.workspaceAccountID) ?? account.id
        return Self.key(provider: "Codex", material: identity)
    }

    nonisolated static func key(provider: String, material: String) -> String {
        "\(provider):\(SHA256.hash(data: Data(material.utf8)))"
    }
}

private final class ResetReminderHostingView: NSHostingView<ResetReminderView> {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }
}

private struct ResetReminderRow: Identifiable {
    let id: String
    let title: String
    let detail: String
    let actionLabel: String?
    let action: (() -> Void)?
    let cancel: (() -> Void)?
}

private struct ResetReminderView: View {
    let rows: [ResetReminderRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(self.rows) { row in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: row.title).font(.headline)
                    Text(verbatim: row.detail).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        if let cancel = row.cancel {
                            Button("Cancel", action: cancel)
                        }
                        if let label = row.actionLabel, let action = row.action {
                            Button(action: action) { Text(verbatim: label) }.buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
        }
        .frame(width: 320)
        .padding(14)
    }
}

extension StatusItemController {
    func startResetReminders() {
        self.resetReminderTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.updateResetReminders()
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                if self == nil { return }
            }
        }
    }

    private func updateResetReminders() {
        self.resetReminders.update(controller: self, now: Date())
    }

    func codexResetReminderOffer(now: Date) -> LemelsonResetReminders.CodexOffer? {
        guard self.store.isEnabled(.codex) else { return nil }
        let primary = self.store.codexSnapshot
        let records = self.store.codexAccountSnapshots
        let inventories = [primary?.codexResetCredits] + records.map(\.snapshot?.codexResetCredits)
        guard inventories.contains(where: { inventory in
            inventory?.availableInventory(at: now).nextExpiringCredit?.expiresAt.map {
                LemelsonResetReminderStage.tracks(remaining: $0.timeIntervalSince(now))
            } == true
        }) else { return nil }
        let accounts = self.store.codexVisibleAccountProjectionWithCurrentManagedAuth().visibleAccounts
        guard let account = accounts.first(where: \.isActive), account.workspaceAccountID != nil else { return nil }
        let record = records.first { $0.id == account.id && $0.account.authFingerprint == account.authFingerprint }
        let primaryEmail = CodexIdentityResolver.normalizeEmail(primary?.identity?.accountEmail)
        let fallback = primaryEmail == CodexIdentityResolver.normalizeEmail(account.email)
            && accounts.filter { $0.email.caseInsensitiveCompare(account.email) == .orderedSame }.count == 1
            ? primary?.codexResetCredits : nil
        guard let snapshot = record?.snapshot?.codexResetCredits ?? fallback else { return nil }
        let inventory = snapshot.availableInventory(at: now)
        let ids = Set(inventory.credits.map(\.id))
        guard ids.count == snapshot.availableCount,
              ids.count == inventory.count,
              let credit = inventory.nextExpiringCredit,
              let expiresAt = credit.expiresAt,
              LemelsonResetReminderStage.tracks(remaining: expiresAt.timeIntervalSince(now))
        else { return nil }
        return .init(account: account, credit: .init(id: credit.id, expiresAt: expiresAt, inventoryIDs: ids))
    }

    func currentResetReminderScope(
        for expected: CodexVisibleAccount, requireOriginalFingerprint: Bool) -> LemelsonCodexResetScope?
    {
        guard self.store.isEnabled(.codex),
              let workspace = ManagedCodexAccount.normalizeWorkspaceAccountID(expected.workspaceAccountID),
              let account = self.store.codexVisibleAccountProjectionWithCurrentManagedAuth().visibleAccounts
                  .first(where: \.isActive),
                  account.id == expected.id,
                  ManagedCodexAccount.normalizeWorkspaceAccountID(account.workspaceAccountID) == workspace,
                  CodexIdentityResolver.normalizeEmail(account.email) == CodexIdentityResolver
                      .normalizeEmail(expected.email),
                      !requireOriginalFingerprint || account.authFingerprint == expected.authFingerprint,
                      let scope = self.lemelsonCodexResetScope(for: account),
                      // The App Server may have rotated the login token. Rebind the same home, owner, and workspace.
                      let credentials = scope.credentials(
                          requireUnexpiredToken: false,
                          requireNativeWorkspace: true,
                          requireMatchingFingerprint: requireOriginalFingerprint),
                      credentials.accountID == workspace
        else { return nil }
        return scope
    }

    func claudeResetReminderOffers(now: Date) -> [LemelsonResetReminders.ClaudeOffer] {
        guard self.store.isEnabled(.claude), let state = LemelsonMenuBarSpendCache.shared.current() else { return [] }
        return state.accounts.flatMap { account in
            UsageClaudeFacts.availableCredits(for: account, now: now).compactMap { credit in
                guard let timestamp = credit.expiresAt,
                      LemelsonResetReminderStage.tracks(remaining: timestamp - now.timeIntervalSince1970)
                else { return nil as LemelsonResetReminders.ClaudeOffer? }
                return LemelsonResetReminders.ClaudeOffer(
                    key: LemelsonResetReminders.key(
                        provider: "Claude", material: "\(account.uuid)\u{1f}\(credit.kind)\u{1f}\(timestamp)"),
                    accountName: self.resetReminderName(account.displayName),
                    kind: credit.kind == "fable" ? "Fable" : credit.kind.capitalized,
                    expiresAt: Date(timeIntervalSince1970: timestamp))
            }
        }.sorted { $0.expiresAt < $1.expiresAt }
    }

    func resetReminderName(_ name: String) -> String {
        self.settings.hidePersonalInfo ? "Account" : name
    }
}
