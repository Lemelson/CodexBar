import AppKit
import CodexBarCore
import CryptoKit
import Foundation
import LemelsonUsageKit
import SwiftUI

enum LemelsonResetReminderStage {
    static let automaticWindow: TimeInterval = 300

    static func minutes(remaining: TimeInterval) -> Int? {
        guard remaining > 0 else { return nil }
        return [5, 15, 30, 60].first { remaining <= Double($0) * 60 }
    }

    static func canApplyAutomatically(
        firstShown: Date, expiresAt: Date, availableCredits: Int, now: Date) -> Bool
    {
        let remaining = expiresAt.timeIntervalSince(now)
        return availableCredits == 1 && remaining > 0 && remaining <= self.automaticWindow
            && expiresAt.timeIntervalSince(firstShown) > self.automaticWindow
    }
}

@MainActor
final class LemelsonResetReminders {
    static let enabledKey = "lemelsonResetRemindersEnabled"
    private static let suppressionKey = "lemelsonResetReminderSuppression"

    struct CodexOffer: Equatable {
        let account: CodexVisibleAccount
        let credit: CodexExactResetCredit

        var key: String {
            LemelsonResetReminders.codexKey(self.account)
        }
    }

    struct ClaudeOffer: Equatable {
        let key: String
        let accountName: String
        let kind: String
        let expiresAt: Date
    }

    private var codex: (offer: CodexOffer, firstShown: Date?)?
    private var claude: ClaudeOffer?
    private var applying: CodexOffer?
    private var cancelled = false
    private var submitted = false
    private var manualRunning = false
    private var panel: NSPanel?
    private var rendered: [String] = []

    var enabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    func beginManual(_ account: CodexVisibleAccount) -> Bool {
        guard self.applying == nil, !self.manualRunning else { return false }
        self.manualRunning = true
        if self.enabled {
            self.suppress(Self.codexKey(account), until: Date().addingTimeInterval(3600))
            if self.codex?.offer.key == Self.codexKey(account) { self.codex = nil }
        }
        return true
    }

    func endManual(_ account: CodexVisibleAccount) {
        self.manualRunning = false
        if self.enabled {
            self.suppress(Self.codexKey(account), until: Date().addingTimeInterval(3600))
        }
    }

    func update(controller: StatusItemController, now: Date) {
        guard self.enabled else {
            if !self.submitted { self.cancelled = true }
            self.codex = nil
            self.claude = nil
            self.hidePanel()
            return
        }

        if self.applying == nil, !self.manualRunning {
            let candidate = controller.codexResetReminderOffer(now: now)
            if let previous = self.codex?.offer, previous != candidate {
                // Inventory or account identity changed. A different credit needs its own warning.
                self.suppress(previous.key, until: previous.credit.expiresAt)
                self.codex = nil
            }
            if let candidate, !self.isSuppressed(candidate.key, now: now), self.codex == nil {
                self.codex = (candidate, nil)
            }
        }
        self.claude = controller.claudeResetReminderOffers(now: now)
            .first { !self.isSuppressed($0.key, now: now) }
        self.render(controller: controller, now: now)

        guard let pending = self.codex, self.panel?.isVisible == true else { return }
        guard let firstShown = pending.firstShown else {
            self.codex?.firstShown = now
            return
        }
        if LemelsonResetReminderStage.canApplyAutomatically(
            firstShown: firstShown,
            expiresAt: pending.offer.credit.expiresAt,
            availableCredits: pending.offer.credit.inventoryIDs.count,
            now: now)
        {
            self.apply(pending.offer, automatically: true, controller: controller)
        }
    }

    private func apply(_ offer: CodexOffer, automatically: Bool, controller: StatusItemController) {
        let now = Date()
        guard self.enabled, self.applying == nil, !self.manualRunning,
              self.codex?.offer == offer, now < offer.credit.expiresAt,
              !self.isSuppressed(offer.key, now: now)
        else { return }
        guard let workspaceID = offer.account.workspaceAccountID,
              let scope = controller.currentResetReminderScope(for: offer.account)
        else {
            self.suppress(offer.key, until: offer.credit.expiresAt)
            self.codex = nil
            self.render(controller: controller, now: now)
            self.notify("The active Codex account changed. Open Usage to review.")
            return
        }

        self.applying = offer
        self.cancelled = false
        self.submitted = false
        self.codex = nil
        self.suppress(offer.key, until: now.addingTimeInterval(3600))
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
                self.update(controller: controller, now: Date())
            }
            let result: CodexExactResetOutcome?
            do {
                result = try await fetcher.consumeExactResetCredit(
                    offer.credit, email: scope.account.email, workspaceID: workspaceID, idempotencyKey: UUID(),
                    maySubmit: { [weak self, weak controller] in
                        guard let self, let controller, self.enabled, !self.cancelled,
                              controller.currentResetReminderScope(for: offer.account) != nil,
                              !automatically
                              || offer.credit.expiresAt.timeIntervalSinceNow <= LemelsonResetReminderStage
                              .automaticWindow
                        else { return false }
                        self.submitted = true
                        self.render(controller: controller, now: Date())
                        return true
                    })
            } catch {
                if !self.cancelled {
                    self.notify(self.submitted
                        ? "The reset could not be confirmed. Check Usage before applying another."
                        : "Could not verify the credit. Please check Codex Usage.")
                }
                return
            }
            switch result {
            case .reset, .alreadyRedeemed:
                self.notify("The selected Codex reset was applied.")
                await ProviderInteractionContext.$current.withValue(.background) {
                    await controller.store.refreshProvider(.codex, codexAccountIDs: [offer.account.id])
                }
            case .noCredit, .nothingToReset, nil:
                if !self.cancelled {
                    self.notify("The selected credit or its eligibility changed. Open Usage to review.")
                }
            }
        }
    }

    private func render(controller: StatusItemController, now: Date) {
        var rows: [ResetReminderRow] = []
        if let offer = self.applying {
            rows.append(ResetReminderRow(
                id: offer.key, title: "Codex · \(controller.resetReminderName(offer.account.displayName))",
                detail: self.submitted ? "Applying the selected credit…" : "Checking the selected credit…",
                actionLabel: nil, action: nil, cancel: self.submitted ? nil : { [weak self, weak controller] in
                    guard let self, let controller, !self.submitted else { return }
                    self.cancelled = true
                    self.render(controller: controller, now: Date())
                }))
        } else if let pending = self.codex,
                  let stage = LemelsonResetReminderStage.minutes(
                      remaining: pending.offer.credit.expiresAt.timeIntervalSince(now))
        {
            let offer = pending.offer
            let hasAutomaticWarning = offer.credit.inventoryIDs.count == 1
                && offer.credit.expiresAt.timeIntervalSince(pending.firstShown ?? now)
                > LemelsonResetReminderStage.automaticWindow
            rows.append(ResetReminderRow(
                id: offer.key, title: "Codex · \(controller.resetReminderName(offer.account.displayName))",
                detail: "Expires within \(stage) min. " + (hasAutomaticWarning
                    ? "Applies in the last 5 min unless canceled."
                    : "Apply manually to use this credit."),
                actionLabel: "Apply now", action: { [weak self, weak controller] in
                    guard let self, let controller else { return }
                    self.apply(offer, automatically: false, controller: controller)
                }, cancel: { [weak self, weak controller] in
                    guard let self, let controller, self.codex?.offer == offer else { return }
                    self.suppress(offer.key, until: offer.credit.expiresAt)
                    self.codex = nil
                    self.render(controller: controller, now: Date())
                }))
        }
        if let offer = self.claude,
           let stage = LemelsonResetReminderStage.minutes(remaining: offer.expiresAt.timeIntervalSince(now))
        {
            rows.append(ResetReminderRow(
                id: offer.key, title: "Claude · \(offer.accountName)",
                detail: "\(offer.kind) reset expires within \(stage) min.",
                actionLabel: "Open Usage", action: {
                    guard let url = URL(string: "https://claude.ai/settings/usage") else { return }
                    NSWorkspace.shared.open(url)
                }, cancel: { [weak self, weak controller] in
                    guard let self, let controller, self.claude == offer else { return }
                    self.suppress(offer.key, until: offer.expiresAt)
                    self.claude = nil
                    self.render(controller: controller, now: Date())
                }))
        }
        if self.cancelled { rows.removeAll { $0.id == self.applying?.key } }
        guard !rows.isEmpty else {
            self.hidePanel()
            return
        }
        let signature = rows.flatMap { [$0.id, $0.title, $0.detail] }
        guard signature != self.rendered || self.panel?.isVisible != true else { return }
        self.rendered = signature

        let panel = self.panel ?? self.makePanel()
        let content = NSHostingView(rootView: ResetReminderView(rows: rows))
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

    private func hidePanel() {
        self.panel?.orderOut(nil)
        self.rendered = []
    }

    private func notify(_ body: String) {
        AppNotifications.shared.post(idPrefix: "codex-exact-reset", title: "Codex reset credit", body: body)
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
        let identity = account.workspaceAccountID ?? account.id
        return Self.key(provider: "Codex", material: identity)
    }

    nonisolated static func key(provider: String, material: String) -> String {
        "\(provider):\(SHA256.hash(data: Data(material.utf8)))"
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
                LemelsonResetReminderStage.minutes(remaining: $0.timeIntervalSince(now)) != nil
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
              LemelsonResetReminderStage.minutes(remaining: expiresAt.timeIntervalSince(now)) != nil
        else { return nil }
        return .init(account: account, credit: .init(id: credit.id, expiresAt: expiresAt, inventoryIDs: ids))
    }

    func currentResetReminderScope(for expected: CodexVisibleAccount) -> LemelsonCodexResetScope? {
        guard self.store.isEnabled(.codex),
              let account = self.store.codexVisibleAccountProjectionWithCurrentManagedAuth().visibleAccounts
                  .first(where: \.isActive),
                  account.id == expected.id, account.workspaceAccountID == expected.workspaceAccountID,
                  account.authFingerprint == expected.authFingerprint,
                  let scope = self.lemelsonCodexResetScope(for: account),
                  let credentials = scope.credentials(), credentials.accountID == account.workspaceAccountID
        else { return nil }
        return scope
    }

    func claudeResetReminderOffers(now: Date) -> [LemelsonResetReminders.ClaudeOffer] {
        guard self.store.isEnabled(.claude), let state = LemelsonMenuBarSpendCache.shared.current() else { return [] }
        return state.accounts.flatMap { account in
            UsageClaudeFacts.availableCredits(for: account, now: now).compactMap { credit in
                guard let timestamp = credit.expiresAt,
                      LemelsonResetReminderStage.minutes(remaining: timestamp - now.timeIntervalSince1970) != nil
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
