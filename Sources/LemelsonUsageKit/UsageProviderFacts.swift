import AppKit
import SwiftUI

// Codex-only facts the Codex page shows inside its card, after the limit rows (`UsageProviderPage(extras:)`).
// The numbers come from CodexBar's own Codex snapshot (the app passes them in); this file only turns them
// into card rows and their hover detail, so the app and the preview draw them the same way.

// Shared urgency thresholds for expiring limit reset credits (Codex and Claude):
//   • under 24 hours: highlight the entire row zone in red (.zoneAlert)
//   • under 3 days:   highlight the row text in red (.textAlert)
//   • 3+ days / none: normal quiet row (.normal)
public enum UsageLimitResetUrgency {
    public static let zoneAlertSeconds: TimeInterval = 24 * 3600
    public static let textAlertSeconds: TimeInterval = 3 * 24 * 3600

    public static func forRemaining(_ seconds: TimeInterval?) -> UsageLimitCardFact.Urgency {
        guard let seconds, seconds.isFinite else { return .normal }
        if seconds < self.zoneAlertSeconds { return .zoneAlert }
        if seconds < self.textAlertSeconds { return .textAlert }
        return .normal
    }
}

/// Top-level expiry alerts for the macOS menu bar spend item and the provider switcher tabs:
///   • Menu bar: < 48h shows a red dot beside `$N`; < 12h adds a red countdown (`↺11h`, `↺45m`).
///   • Provider tabs (B4): < 48h tints the tab's icon & title red + corner dot; < 24h adds a red wash.
public enum UsageResetBannerAlert {
    public static let menuBarDotSeconds: TimeInterval = 48 * 3600
    public static let menuBarTimerSeconds: TimeInterval = 12 * 3600
    public static let tabTextAlertSeconds: TimeInterval = 48 * 3600
    public static let tabZoneAlertSeconds: TimeInterval = 24 * 3600

    public enum MenuBarState: Sendable, Equatable {
        case none
        case dot
        case dotAndTimer(String)
    }

    public struct ExpiringCredit: Sendable, Equatable {
        public let provider: String
        public let accountName: String
        public let expiresAt: Date
        public let remaining: TimeInterval

        public init(provider: String, accountName: String, expiresAt: Date, remaining: TimeInterval) {
            self.provider = provider
            self.accountName = accountName
            self.expiresAt = expiresAt
            self.remaining = remaining
        }
    }

    /// Compact countdown for the menu bar when < 12h remain: "11h", "2h", "45m", "1m".
    public static func compactTimer(remaining: TimeInterval) -> String {
        let minutes = max(1, Int((remaining / 60).rounded(.up)))
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = max(1, Int((remaining / 3600).rounded(.down)))
        return "\(hours)h"
    }

    public static func menuBarState(soonestRemaining: TimeInterval?) -> MenuBarState {
        guard let remaining = soonestRemaining, remaining.isFinite, remaining > 0 else { return .none }
        if remaining < self.menuBarTimerSeconds {
            return .dotAndTimer(self.compactTimer(remaining: remaining))
        }
        if remaining < self.menuBarDotSeconds {
            return .dot
        }
        return .none
    }

    public static func tabUrgency(soonestRemaining: TimeInterval?) -> UsageLimitCardFact.Urgency {
        guard let remaining = soonestRemaining, remaining.isFinite, remaining > 0 else { return .normal }
        if remaining < self.tabZoneAlertSeconds { return .zoneAlert }
        if remaining < self.tabTextAlertSeconds { return .textAlert }
        return .normal
    }

    /// All Claude and Codex reset credits expiring within `horizon`, soonest first.
    /// Merges live CodexBar readings into `state.codex` the same way `UsageCodexPage` does.
    public static func expiringCredits(
        state: UsagePanelState?,
        codexLive: [String: UsageCodexLive] = [:],
        showsClaude: Bool = true,
        showsCodex: Bool = true,
        now: Date,
        within horizon: TimeInterval = menuBarDotSeconds) -> [ExpiringCredit]
    {
        let nowTs = now.timeIntervalSince1970
        var results: [ExpiringCredit] = []

        if showsClaude, let state {
            for account in state.accounts {
                for credit in UsageClaudeFacts.availableCredits(for: account, now: now) {
                    guard let ts = credit.expiresAt else { continue }
                    let remaining = ts - nowTs
                    if remaining > 0, remaining < horizon {
                        results.append(ExpiringCredit(
                            provider: "Claude",
                            accountName: account.displayName,
                            expiresAt: Date(timeIntervalSince1970: ts),
                            remaining: remaining))
                    }
                }
            }
        }

        if showsCodex {
            if let codex = state?.codex {
                let entries = UsageCodexPage.entries(of: codex, live: codexLive)
                for entry in entries {
                    guard let resets = entry.credits?.resetCredits else { continue }
                    for ts in resets.compactMap(\.self) {
                        let remaining = ts - nowTs
                        if remaining > 0, remaining < horizon {
                            results.append(ExpiringCredit(
                                provider: "Codex",
                                accountName: entry.account.displayName,
                                expiresAt: Date(timeIntervalSince1970: ts),
                                remaining: remaining))
                        }
                    }
                }
            } else if !codexLive.isEmpty {
                var seen = Set<Int>()
                for (key, live) in codexLive.sorted(by: { $0.key < $1.key }) {
                    guard let resets = live.resetCredits else { continue }
                    for date in resets.compactMap(\.self) {
                        let remaining = date.timeIntervalSince(now)
                        let bucket = Int(date.timeIntervalSince1970.rounded())
                        if remaining > 0, remaining < horizon, seen.insert(bucket).inserted {
                            results.append(ExpiringCredit(
                                provider: "Codex",
                                accountName: key,
                                expiresAt: date,
                                remaining: remaining))
                        }
                    }
                }
            }
        }

        return results.sorted { $0.remaining < $1.remaining }
    }
}

public enum UsageCodexFacts {
    /// The credits balance (when positive) and the limit reset credits, in this order; a fact without data is left out.
    ///   - creditsLeft: the credits balance CodexBar shows on its Codex card (`CreditsSnapshot.displayRemaining`);
    ///     zero or negative balances are hidden.
    ///   - creditsNote: CodexBar's own line under the balance (a monthly credit cap, why the balance is
    ///     unavailable), shown in the detail panel.
    ///   - resetCredits: expiry of each available limit reset credit, soonest first (nil: no expiry); nil when
    ///     CodexBar has no reset credit data or hides it.
    @MainActor
    public static func extras(
        creditsLeft: Double?,
        creditsNote: String? = nil,
        resetCredits: [Date?]?,
        now: Date,
        detailWidth: CGFloat = UsageProviderPage.defaultDetailWidth,
        resetActions: UsageResetActions? = nil,
        resetLedgerKey: String? = nil,
        resetMeasuredAt: Double? = nil) -> [UsageProviderPage.Extra]
    {
        var extras: [UsageProviderPage.Extra] = []
        if let creditsLeft, creditsLeft.isFinite, creditsLeft > 0 {
            let note = creditsNote?.trimmingCharacters(in: .whitespacesAndNewlines)
            var lines = [
                UsageLimitCardFactDetail.Line(label: "Balance", value: self.exact(creditsLeft) + " credits"),
                UsageLimitCardFactDetail.Line(
                    label: "Covers",
                    value: "Codex CLI, IDE, app, web & ChatGPT overage (metered by tokens)"),
                UsageLimitCardFactDetail.Line(
                    label: "OpenAI API",
                    value: "Separate billing — cannot be used with API keys on platform.openai.com"),
            ]
            if let note, !note.isEmpty {
                lines.append(.init(label: "Note", value: note))
            }
            extras.append(.init(
                fact: UsageLimitCardFact(
                    id: "credits",
                    symbol: "creditcard",
                    title: "Credits",
                    value: "\(self.credits(creditsLeft)) left"),
                detail: { [lines] in
                    AnyView(UsageLimitCardFactDetail(
                        title: "Codex credits",
                        text: "Extra usage balance for your ChatGPT / Codex plan. OpenAI draws from it only after your included 5-hour or weekly limits run out.",
                        lines: lines,
                        labelWidth: 68,
                        width: detailWidth))
                }))
        }
        if let resetCredits, !resetCredits.isEmpty {
            let expirations = resetCredits.compactMap(\.self)
            let next = expirations.min()
            let soonestRemaining = next.map { $0.timeIntervalSince(now) }
            let urgency = UsageLimitResetUrgency.forRemaining(soonestRemaining)
            let caption: String = if let remaining = soonestRemaining {
                {
                    let hasDistinct = Set(expirations.map { Int($0.timeIntervalSince1970.rounded()) }).count > 1
                        || expirations.count < resetCredits.count
                    let prefix = hasDistinct ? "Next expires in" : "Expires in"
                    return "\(prefix) \(UsageFormat.duration(remaining))"
                }()
            } else {
                "No expiry date"
            }
            let currentYear = Calendar.current.component(.year, from: now)
            let lines = resetCredits.enumerated().map { index, date -> UsageLimitCardFactDetail.Line in
                let remaining = date.map { $0.timeIntervalSince(now) }
                let lineUrgency = UsageLimitResetUrgency.forRemaining(remaining)
                let value: String = if let date, let remaining {
                    {
                        let sameYear = Calendar.current.component(.year, from: date) == currentYear
                        let pattern = sameYear ? "EEE MMM d, HH:mm" : "MMM d, yyyy, HH:mm"
                        return "expires in \(UsageFormat.duration(remaining)) · "
                            + UsageFormat.format(date, pattern)
                    }()
                } else {
                    "no expiry date"
                }
                return UsageLimitCardFactDetail.Line(
                    label: "\(index + 1).",
                    value: value,
                    urgency: lineUrgency)
            }
            var detail = UsageLimitCardFactDetail(
                title: "Limit reset credits",
                text: "Each one resets a Codex usage limit once. Unused ones expire.",
                lines: lines,
                width: detailWidth)
            detail.resetSection = resetActions.map {
                UsageResetActionSection(
                    kinds: [.codex],
                    actions: $0,
                    ledgerKey: resetLedgerKey,
                    measuredAt: resetMeasuredAt)
            }
            extras.append(.init(
                fact: UsageLimitCardFact(
                    id: "reset-credits",
                    symbol: "arrow.counterclockwise",
                    title: "Limit reset credits",
                    value: "\(resetCredits.count) available",
                    caption: caption,
                    urgency: urgency),
                resetDetail: detail))
        }
        return extras
    }

    /// "58,169.35": the balance with its cents, for the detail.
    static func exact(_ value: Double) -> String {
        let cents = Int((max(0, value) * 100).rounded())
        let whole = cents / 100
        let wholeText = whole >= 100 ? self.credits(Double(whole)) : String(whole)
        return wholeText + String(format: ".%02d", cents % 100)
    }

    /// "58,169": whole credits with thousands separators; below 100 one decimal ("12.5").
    static func credits(_ value: Double) -> String {
        guard value >= 100 else { return String(format: value == value.rounded() ? "%.0f" : "%.1f", value) }
        let digits = String(Int(value.rounded(.down)))
        var result = ""
        for (offset, character) in digits.reversed().enumerated() {
            if offset > 0, offset % 3 == 0 {
                result.append(",")
            }
            result.append(character)
        }
        return String(result.reversed())
    }
}

// Claude-only facts shown inside a Claude account card, after its limit rows.
// The inventory comes from the collector (`account.resetCredits`, sanitized from `cedar_ember`).
public enum UsageClaudeFacts {
    private static let kindOrder: [String: Int] = [
        "full": 0,
        "weekly": 1,
        "fable": 2,
        "session": 3,
        "other": 4,
    ]

    private static let captionKinds: [(key: String, label: String)] = [
        ("full", "full"),
        ("weekly", "weekly"),
        ("fable", "Fable"),
        ("session", "session"),
        ("other", "other"),
    ]

    /// Available Claude limit reset credits for one account, filtered to unexpired grants at `now`, soonest first.
    public static func availableCredits(
        for account: UsagePanelState.Account,
        now: Date) -> [UsagePanelState.Account.ResetCredits.Credit]
    {
        guard let credits = account.resetCredits?.credits, !credits.isEmpty else { return [] }
        let nowTs = now.timeIntervalSince1970
        return credits
            .filter { credit in
                credit.expiresAt.map { $0 > nowTs } ?? true
            }
            .sorted { lhs, rhs in
                switch (lhs.expiresAt, rhs.expiresAt) {
                case let (lhsTs?, rhsTs?) where lhsTs != rhsTs:
                    lhsTs < rhsTs
                case (_?, nil):
                    true
                case (nil, _?):
                    false
                default:
                    (self.kindOrder[lhs.kind] ?? 99) < (self.kindOrder[rhs.kind] ?? 99)
                }
            }
    }

    @MainActor
    public static func extras(
        for account: UsagePanelState.Account,
        now: Date,
        showsResetCredits: Bool = true,
        detailWidth: CGFloat = UsageProviderPage.defaultDetailWidth,
        resetActions: UsageResetActions? = nil) -> [UsageProviderPage.Extra]
    {
        guard showsResetCredits else { return [] }
        let available = self.availableCredits(for: account, now: now)
        guard !available.isEmpty else { return [] }

        let nowTs = now.timeIntervalSince1970
        var counts: [String: Int] = [:]
        for credit in available {
            let key = self.kindOrder[credit.kind] != nil ? credit.kind : "other"
            counts[key, default: 0] += 1
        }
        var captionParts = self.captionKinds.compactMap { entry -> String? in
            guard let count = counts[entry.key], count > 0 else { return nil }
            return "\(count) \(entry.label)"
        }
        let expirations = available.compactMap(\.expiresAt)
        let soonestRemaining = expirations.min().map { $0 - nowTs }
        let urgency = UsageLimitResetUrgency.forRemaining(soonestRemaining)
        if let remaining = soonestRemaining {
            let hasDistinctExpiries = Set(expirations.map { Int($0.rounded()) }).count > 1
                || expirations.count < available.count
            let prefix = hasDistinctExpiries ? "next expires in" : "expires in"
            captionParts.append("\(prefix) \(UsageFormat.duration(remaining))")
        } else {
            captionParts.append("no expiry date")
        }
        let caption = captionParts.joined(separator: " · ")

        let currentYear = Calendar.current.component(.year, from: now)
        let lines = available.enumerated().map { index, credit in
            let kindLabel = self.detailKindLabel(for: credit.kind)
            let remaining = credit.expiresAt.map { $0 - nowTs }
            let lineUrgency = UsageLimitResetUrgency.forRemaining(remaining)
            let expiryText: String = if let ts = credit.expiresAt, let remaining {
                {
                    let date = Date(timeIntervalSince1970: ts)
                    let sameYear = Calendar.current.component(.year, from: date) == currentYear
                    let pattern = sameYear ? "EEE MMM d, HH:mm" : "MMM d, yyyy, HH:mm"
                    return "expires in \(UsageFormat.duration(remaining)) · \(UsageFormat.format(date, pattern))"
                }()
            } else {
                "no expiry date"
            }
            return UsageLimitCardFactDetail.Line(
                label: "\(index + 1).",
                value: "\(kindLabel) · \(expiryText)",
                urgency: lineUrgency)
        }

        var detail = UsageLimitCardFactDetail(
            title: "Limit reset credits",
            text: "Each one resets a Claude usage limit once. Unused ones expire.",
            lines: lines,
            width: detailWidth)
        let kinds = UsageResetKind.allCases.filter { $0 != .codex && counts[$0.rawValue] != nil }
        detail.resetSection = resetActions.map {
            UsageResetActionSection(
                kinds: kinds,
                actions: kinds.isEmpty ? .unavailable("This reset type is unavailable") : $0,
                ledgerKey: "claude:\(account.uuid.lowercased())",
                measuredAt: account.resetCredits?.measuredAt ?? account.lastMeasuredAt)
        }
        return [
            .init(
                fact: UsageLimitCardFact(
                    id: "reset-credits",
                    symbol: "arrow.counterclockwise",
                    title: "Limit reset credits",
                    value: "\(available.count) available",
                    caption: caption,
                    urgency: urgency),
                resetDetail: detail),
        ]
    }

    private static func detailKindLabel(for kind: String) -> String {
        switch kind {
        case "full": "Full"
        case "weekly": "Weekly"
        case "fable": "Fable"
        case "session": "Session"
        default: "Limit reset"
        }
    }
}

/// The hover detail of a card fact: a title, one sentence, and a short list.
public struct UsageLimitCardFactDetail: View {
    public struct Line: Hashable, Sendable {
        public let label: String
        public let value: String
        public let urgency: UsageLimitCardFact.Urgency

        public init(label: String, value: String, urgency: UsageLimitCardFact.Urgency = .normal) {
            self.label = label
            self.value = value
            self.urgency = urgency
        }
    }

    let title: String
    let text: String
    let lines: [Line]
    /// When set, labels align left inside a fixed column (key-value tables); nil keeps compact right-aligned index labels.
    let labelWidth: CGFloat?
    let width: CGFloat
    var resetSection: UsageResetActionSection?
    var resetContent: UsageResetActionView?

    public init(
        title: String,
        text: String,
        lines: [Line],
        labelWidth: CGFloat? = nil,
        width: CGFloat = UsageProviderPage.defaultDetailWidth)
    {
        self.title = title
        self.text = text
        self.lines = lines
        self.labelWidth = labelWidth
        self.width = width
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(self.title)
                .font(.system(size: 12.5, weight: .semibold))
            Text(self.text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: self.labelWidth != nil ? 6 : 4) {
                ForEach(self.lines, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: self.labelWidth != nil ? 8 : 6) {
                        if let labelWidth = self.labelWidth {
                            Text(line.label)
                                .foregroundStyle(.secondary)
                                .frame(width: labelWidth, alignment: .leading)
                        } else {
                            Text(line.label)
                                .foregroundStyle(line.urgency == .normal ? AnyShapeStyle(.secondary) : AnyShapeStyle(UsagePalette.paceBad))
                                .frame(minWidth: 16, alignment: .trailing)
                        }
                        Text(line.value)
                            .monospacedDigit()
                            .fontWeight(line.urgency == .zoneAlert ? .semibold : .regular)
                            .foregroundStyle(line.urgency == .normal ? AnyShapeStyle(.primary) : AnyShapeStyle(UsagePalette.paceBad))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 11))
                }
            }
            if let resetContent {
                resetContent
            } else if let resetSection {
                UsageResetActionView(section: resetSection)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: self.width, alignment: .leading)
    }
}

extension UsageProviderPage.Extra {
    @MainActor
    fileprivate init(fact: UsageLimitCardFact, resetDetail: UsageLimitCardFactDetail) {
        var hoverView: (@MainActor () -> NSView)?
        if resetDetail.resetSection != nil {
            hoverView = { UsageResetFactHostingView(rootView: resetDetail) }
        }
        self.init(fact: fact, detail: { AnyView(resetDetail) }, hoverView: hoverView)
    }
}
