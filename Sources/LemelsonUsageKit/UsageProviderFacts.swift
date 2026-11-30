import SwiftUI

// Codex-only facts the Codex page shows inside its card, after the limit rows (`UsageProviderPage(extras:)`).
// The numbers come from CodexBar's own Codex snapshot (the app passes them in); this file only turns them
// into card rows and their hover detail, so the app and the preview draw them the same way.

public enum UsageCodexFacts {
    /// The credits balance and the limit reset credits, in this order; a fact without data is left out.
    ///   - creditsLeft: the credits balance CodexBar shows on its Codex card (`CreditsSnapshot.displayRemaining`).
    ///   - creditsNote: CodexBar's own line under the balance (a monthly credit cap, why the balance is
    ///     unavailable), shown as is.
    ///   - resetCredits: expiry of each available limit reset credit, soonest first (nil: no expiry); nil when
    ///     CodexBar has no reset credit data or hides it.
    @MainActor
    public static func extras(
        creditsLeft: Double?,
        creditsNote: String? = nil,
        resetCredits: [Date?]?,
        now: Date,
        detailWidth: CGFloat = UsageProviderPage.defaultDetailWidth) -> [UsageProviderPage.Extra]
    {
        var extras: [UsageProviderPage.Extra] = []
        if let creditsLeft, creditsLeft.isFinite {
            let note = creditsNote?.trimmingCharacters(in: .whitespacesAndNewlines)
            var lines = [UsageLimitCardFactDetail.Line(label: "Balance", value: self.exact(creditsLeft) + " credits")]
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
                        title: "Credits",
                        text: "Credits pay for Codex use past your plan's limits; OpenAI takes them only then.",
                        lines: lines,
                        width: detailWidth))
                }))
        }
        if let resetCredits, !resetCredits.isEmpty {
            let next = resetCredits.compactMap(\.self).min()
            let caption = next.map { "Next one expires in \(UsageFormat.duration($0.timeIntervalSince(now)))" }
                ?? "No expiry date"
            let lines = resetCredits.enumerated().map { index, date in
                UsageLimitCardFactDetail.Line(
                    label: "\(index + 1).",
                    value: date.map {
                        "expires in \(UsageFormat.duration($0.timeIntervalSince(now))) · "
                            + UsageFormat.format($0, "EEE MMM d, HH:mm")
                    } ?? "no expiry date")
            }
            extras.append(.init(
                fact: UsageLimitCardFact(
                    id: "reset-credits",
                    symbol: "arrow.counterclockwise",
                    title: "Limit reset credits",
                    value: "\(resetCredits.count) available",
                    caption: caption),
                detail: {
                    AnyView(UsageLimitCardFactDetail(
                        title: "Limit reset credits",
                        text: "Each one resets a Codex usage limit once. Unused ones expire.",
                        lines: lines,
                        width: detailWidth))
                }))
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
        detailWidth: CGFloat = UsageProviderPage.defaultDetailWidth) -> [UsageProviderPage.Extra]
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
        if let soonest = expirations.min() {
            let hasDistinctExpiries = Set(expirations.map { Int($0.rounded()) }).count > 1
                || expirations.count < available.count
            let prefix = hasDistinctExpiries ? "next expires in" : "expires in"
            captionParts.append("\(prefix) \(UsageFormat.duration(soonest - nowTs))")
        } else {
            captionParts.append("no expiry date")
        }
        let caption = captionParts.joined(separator: " · ")

        let currentYear = Calendar.current.component(.year, from: now)
        let lines = available.enumerated().map { index, credit in
            let kindLabel = self.detailKindLabel(for: credit.kind)
            let expiryText: String = if let ts = credit.expiresAt {
                {
                    let date = Date(timeIntervalSince1970: ts)
                    let sameYear = Calendar.current.component(.year, from: date) == currentYear
                    let pattern = sameYear ? "EEE MMM d, HH:mm" : "MMM d, yyyy, HH:mm"
                    return "expires in \(UsageFormat.duration(ts - nowTs)) · \(UsageFormat.format(date, pattern))"
                }()
            } else {
                "no expiry date"
            }
            return UsageLimitCardFactDetail.Line(
                label: "\(index + 1).",
                value: "\(kindLabel) · \(expiryText)")
        }

        return [
            .init(
                fact: UsageLimitCardFact(
                    id: "reset-credits",
                    symbol: "arrow.counterclockwise",
                    title: "Limit reset credits",
                    value: "\(available.count) available",
                    caption: caption),
                detail: {
                    AnyView(UsageLimitCardFactDetail(
                        title: "Limit reset credits",
                        text: "Each one resets a Claude usage limit once. Unused ones expire.",
                        lines: lines,
                        width: detailWidth))
                }),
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

        public init(label: String, value: String) {
            self.label = label
            self.value = value
        }
    }

    let title: String
    let text: String
    let lines: [Line]
    let width: CGFloat

    public init(title: String, text: String, lines: [Line], width: CGFloat = UsageProviderPage.defaultDetailWidth) {
        self.title = title
        self.text = text
        self.lines = lines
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
            VStack(alignment: .leading, spacing: 4) {
                ForEach(self.lines, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(line.label)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 16, alignment: .trailing)
                        Text(line.value)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 11))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: self.width, alignment: .leading)
    }
}
