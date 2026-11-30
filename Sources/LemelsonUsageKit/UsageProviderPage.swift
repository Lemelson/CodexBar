import AppKit
import CryptoKit
import Foundation
import SwiftUI

// MARK: - The page as menu rows

/// One page for a provider with a single account (Antigravity, Codex), in place of its stock card, built
/// from the same parts as the Claude pages:
///
///   limit card     `UsageLimitCardHeader`, a `UsageLimitCardRow` per window (`.single` sources), the app's
///                  compact facts (`extras`, e.g. Codex credits), as on Claude Limits
///   spend          `UsageSpendHeader` + `UsagePeriodStack` + `UsageSpendDayChart` + `UsageModelRows`, as on
///                  Claude Spend, split by the provider's models; hovering a day shows `chartDayDetail` in the
///                  hover panel, dragging across days zooms (`UsageChartPointer`)
///   footer         `UsageFooterView`, one line, as on Claude
///   line rows      "Plan worth" and "Prompt cache" (`UsagePageLineRow`): one line each with the whole story in
///                  the hover panel; placed by the menu above its action rows (`lineRows`). The value panel is
///                  Claude Value's card (`UsageValueBlock`) and its month chart.
///
/// What differs between providers is a `UsageProviderSpec` (name, tint, model names, price words).
///
/// Menu integration, parallel to `addLemelsonLimits` in `StatusItemController+LemelsonUsagePanel.swift`:
///
///     guard let page = UsageProviderPage(spec: .codex, state: state, now: now, width: width) else { stock }
///     for row in page.rows {
///         let item = makeMenuCardItem(row.inCard ? LemelsonHighlightBridge(content: row.view) : row.view,
///                                     id: row.id, width: width,
///                                     heightCacheScope: row.heightCacheScope,
///                                     heightCacheFingerprint: row.heightFingerprint,
///                                     containsInteractiveControls: row.hasControls,
///                                     layout: row.inCard ? .joined : .standalone,
///                                     onClick: row.detail == nil ? nil : {})
///         // Rows with `detail`: register it with the hover panel under `row.id`.
///         if row.separatorAfter { menu.addItem(.separator()) }
///     }
///
/// Every view is laid out at the fixed `width` it was given; hover details at `detailWidth`. Ids are stable
/// across rebuilds. Limit rows start with `lemelsonLimit-<provider>-` (the prefix the hover wiring looks
/// for), every other id with `spec.idPrefix` (the prefix the warm-row recycling looks for).
@MainActor
public struct UsageProviderPage {
    public enum Part: Equatable, Sendable {
        /// The card header: name, plan, age of an old reading.
        case header
        /// A 5-hour or weekly limit row; has a hover detail.
        case limit(UsagePanelState.WindowKind)
        /// One sentence instead of the limit rows: no quota readings yet, or the collector's step failed.
        case notice
        /// A compact fact the app put inside the card, by its id.
        case fact(String)
        /// Totals, per-day chart and models; contains the period switch when the history is long enough.
        case spend
        /// The prompt cache row: not in `rows`, see `lineRows`.
        case cache
        /// What the plan is worth at API prices ("Plan worth"); not in `rows`, see `lineRows`. Absent without a
        /// rate or a reason.
        case value
        /// What is estimated, when the summary was updated: one line.
        case footer
    }

    public struct Row: Identifiable {
        public let id: String
        public let part: Part
        /// The row content, already framed to the page width.
        public let view: AnyView
        /// The hover detail, built on demand at `detailWidth`; nil for rows without one.
        public let detail: (@MainActor () -> AnyView)?
        /// The row has a control that takes clicks (the period switch).
        public let hasControls: Bool
        /// A menu separator goes after this row.
        public let separatorAfter: Bool
        /// A slice of the limit card: lay it out joined to its neighbours (no row padding); it draws its own
        /// highlight and chevron, so it wants the highlight state but no chevron from the menu.
        public let inCard: Bool
        public let heightCacheScope: String
        /// Changes when the row's height may change: the summary was rewritten, or ten minutes passed
        /// (the age of a reading changes the caption length).
        public let heightFingerprint: String
        public var hoverView: (@MainActor () -> NSView)?
    }

    /// A compact row the app adds to the card after the limit rows (Codex: credits balance, limit reset
    /// credits), with an optional hover detail.
    public struct Extra {
        public let fact: UsageLimitCardFact
        public let detail: (@MainActor () -> AnyView)?

        public let hoverView: (@MainActor () -> NSView)?

        public init(
            fact: UsageLimitCardFact,
            detail: (@MainActor () -> AnyView)? = nil,
            hoverView: (@MainActor () -> NSView)? = nil)
        {
            self.fact = fact
            self.detail = detail
            self.hoverView = hoverView
        }

        @MainActor
        public func hoverEntry(key: String, width: CGFloat) -> UsageHoverEntry? {
            if let hoverView { return UsageHoverEntry(key: key, width: width, content: .view(hoverView)) }
            return self.detail.map { UsageHoverEntry.swiftUI(key: key, width: width, $0) }
        }
    }

    public static let defaultDetailWidth: CGFloat = 340
    /// The per-day chart is lower than on Claude Spend: here it shares the page with the limits.
    static let chartHeight: CGFloat = 84

    public let spec: UsageProviderSpec
    public let block: UsageProviderBlock
    public let rows: [Row]
    public let detailWidth: CGFloat
    /// The one-line "Plan worth" row, with the value card in its detail panel; nil without a value.
    public let valueRow: Row?
    /// The one-line "Prompt cache" row, with its detail panel; nil without cache data.
    public let cacheRow: Row?
    /// The day panel of the spend chart (hovering a day, dragging a span), for the hover panel: register
    /// `build` under `key` (`spec.spendChartID + ":day"`). Nil without spend.
    public let chartDayDetail: (key: String, build: @MainActor () -> AnyView)?

    /// The one-line rows for the menu's footer area (above Status Page), in order: "Plan worth", "Prompt cache".
    /// Not part of `rows`: the menu places them among its own action rows, as on the Claude pages.
    public var lineRows: [Row] {
        [self.valueRow, self.cacheRow].compactMap(\.self)
    }

    /// Nil when the summary has no block for this provider: then the stock card stays.
    /// `account` is a quiet line under the card name (Codex: the e-mail CodexBar's own Codex card shows); nil
    /// leaves it out. `accountKey` is the key CodexBar files the shown account's history under: when the
    /// collector's limits are of another account (`quotaSource.accountKey`), one notice takes the place of the
    /// limit rows instead of one account's numbers under another's name. `clock` gives the time a hover detail is built at (as for Claude, the moment it is first shown);
    /// the preview passes its fixed time.
    public init?(
        spec: UsageProviderSpec,
        state: UsagePanelState,
        now: Date,
        width: CGFloat,
        detailWidth: CGFloat = UsageProviderPage.defaultDetailWidth,
        refreshing: Bool = false,
        account: String? = nil,
        accountKey: String? = nil,
        extras: [Extra] = [],
        clock: @escaping @MainActor () -> Date = { Date() })
    {
        guard let block = spec.block(in: state) else { return nil }
        self.spec = spec
        self.block = block
        self.detailWidth = detailWidth
        let stamp = Int(state.generatedAt)
        let ageBucket = Int(now.timeIntervalSince1970 / 600)
        let fingerprint = "\(stamp):\(ageBucket)"
        let scope = "lemelson-\(spec.key.rawValue)-"
        var rows: [Row] = []
        func add(
            _ part: Part,
            _ name: String,
            _ view: some View,
            separatorAfter: Bool = false,
            hasControls: Bool = false,
            inCard: Bool = false,
            fingerprint extra: String = "",
            detail: (@MainActor () -> AnyView)? = nil)
        {
            let id: String = if case let .limit(kind) = part {
                spec.limitRowPrefix + kind.rawValue
            } else {
                spec.idPrefix + name
            }
            rows.append(Row(
                id: id,
                part: part,
                view: AnyView(view),
                detail: detail,
                hasControls: hasControls,
                separatorAfter: separatorAfter,
                inCard: inCard,
                heightCacheScope: scope + name,
                heightFingerprint: fingerprint + extra))
        }

        // The card: header, then the limit rows (or one notice), then the app's facts.
        let style = spec.cardStyle
        let windows = block.limitWindows
        // The collector's numbers belong to another account than the one CodexBar shows: its limits, plan,
        // reading age and plan worth are left out (spend on this Mac stays: it is not per account).
        let otherAccount = block.error == nil && Self.limitsOfAnotherAccount(block, shown: accountKey)
        let notice: (text: String, detail: String?)? = if let error = block.error {
            ("\(spec.name)'s data could not be read this time.", error)
        } else if otherAccount {
            ("No limits collected yet for this \(spec.name) account.", nil)
        } else if windows.isEmpty {
            ("No quota readings yet: CodexBar has not recorded a 5-hour or weekly window.", nil)
        } else {
            nil
        }
        let slices = (notice == nil ? windows.count : 1) + extras.count
        var slice = 0
        func isLast() -> Bool {
            slice += 1
            return slice == slices
        }
        add(.header, "header", UsageLimitCardHeader(
            name: spec.name,
            style: style,
            plan: otherAccount ? nil : spec.shortPlan(block.account.planName ?? block.worth?.planName),
            measuredAt: otherAccount ? nil : block.account.measuredAt,
            now: now,
            note: account.map { UsageLimitCardHeader.Note($0, isWarning: false) },
            width: width,
            hasLimits: slices > 0), separatorAfter: slices == 0, inCard: true,
            fingerprint: (account == nil ? "" : ":account") + (otherAccount ? ":other" : ""))
        if let notice {
            let last = isLast()
            add(.notice, "notice", UsageLimitCardNoticeRow(
                text: notice.text, detail: notice.detail, style: style, width: width, last: last),
                separatorAfter: last, inCard: true)
        } else {
            for (index, (kind, window)) in windows.enumerated() {
                let last = isLast()
                add(
                    .limit(kind),
                    "limit-\(kind.rawValue)",
                    UsageLimitCardRow(
                        kind: kind,
                        window: window,
                        style: style,
                        now: now,
                        width: width,
                        sources: spec.sources(for: window, block: block),
                        sessionsLeft: block.sessionsLeft(for: kind, now: now),
                        sessionsNote: block.sessionsMeasuringCaption(for: kind, now: now),
                        last: last,
                        afterHeader: index == 0),
                    separatorAfter: last,
                    inCard: true,
                    fingerprint: Self.splitFingerprint(window),
                    detail: {
                        AnyView(Self.detail(
                            kind: kind, window: window, block: block, now: clock(), width: detailWidth, spec: spec))
                    })
            }
        }
        for extra in extras {
            let last = isLast()
            add(
                .fact(extra.fact.id),
                "fact-\(extra.fact.id)",
                UsageLimitCardFactRow(
                    fact: extra.fact, style: style, width: width, last: last, hasDetail: extra.detail != nil),
                separatorAfter: last,
                inCard: true,
                fingerprint: ":" + (extra.fact.caption ?? ""),
                detail: extra.detail)
        }

        // Spend and the value read the same numbers: built once per page.
        let spend = block.error == nil ? UsageProviderSpend(block: block, spec: spec, now: now) : nil
        if let spend {
            // The zoom chip's ✕ is a control too, also on a page without a period switch.
            add(.spend, "spend", UsageProviderSpendView(spend: spend, spec: spec, width: width),
                separatorAfter: true, hasControls: spend.offered.count > 1 || spend.hasSpend)
        }
        self.chartDayDetail = spend.flatMap { spend -> (key: String, build: @MainActor () -> AnyView)? in
            guard spend.hasSpend else { return nil }
            let catalog = spend.dayDetailCatalog(spec: spec, now: now)
            return (key: catalog.panelKey, build: {
                AnyView(UsageDayDetailPanelView(catalog: catalog, width: detailWidth))
            })
        }
        add(.footer, "footer", UsageFooterView(
            state: state,
            now: now,
            width: width,
            refreshing: refreshing,
            showsLegend: false,
            showsYouChip: false,
            note: Self.footnote(block, spec: spec),
            compact: true), separatorAfter: true)
        self.rows = rows

        let until = state.generatedDate
        self.valueRow = (otherAccount ? nil : spend)
            .flatMap { UsageProviderWorth(block: block, spec: spec, spend: $0) }.map { worth in
            Row(
                id: spec.idPrefix + "value",
                part: .value,
                view: AnyView(UsagePageLineRow(title: "Plan worth", value: worth.headline, width: width)),
                detail: {
                    AnyView(UsageProviderValueView(
                        worth: worth, block: block, spec: spec, width: detailWidth, until: until))
                },
                hasControls: false,
                separatorAfter: false,
                inCard: false,
                heightCacheScope: scope + "value",
                heightFingerprint: fingerprint)
        }
        self.cacheRow = UsageCacheSummary.provider(block, spec: spec).map { summary in
            Row(
                id: summary.rowID,
                part: .cache,
                view: AnyView(UsageCacheRowView(summary: summary, width: width)),
                detail: { AnyView(UsageCachePanelView(summary: summary, width: detailWidth)) },
                hasControls: false,
                separatorAfter: false,
                inCard: false,
                heightCacheScope: scope + "cache",
                heightFingerprint: fingerprint)
        }
    }

    /// The collector names the account its limits come from, the app names the account it shows, and the
    /// two differ. The collector writes `quotaSource.account` as a short hash of CodexBar's key (the first 12
    /// hex characters of its SHA-256, `usage/quota_provider.py` `account_hash`), so the key is compared both
    /// as is and hashed. Unknown on either side: no check (older summaries, a history not loaded yet).
    public static func limitsOfAnotherAccount(_ block: UsageProviderBlock, shown: String?) -> Bool {
        guard let shown, !shown.isEmpty, let collected = block.quotaSource?.accountKey?.lowercased() else {
            return false
        }
        if shown.lowercased() == collected { return false }
        // A hash shorter than 8 characters would match too easily; such a name is taken as a key only.
        return !(collected.count >= 8 && Self.accountHash(shown).hasPrefix(collected))
    }

    /// The SHA-256 of an account key in lowercase hex: the collector's short account name is its prefix.
    static func accountHash(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// What of a window's split changes its row: the chips under the bar can wrap, so the row's height
    /// follows the method and the rounded parts.
    nonisolated static func splitFingerprint(_ window: UsagePanelState.Window) -> String {
        guard let split = window.split else { return "" }
        let parts = [split.youPct, split.othersPct, split.unknownPct].map { String(Int($0.rounded())) }
        return ":\(split.method.rawValue)\(split.preliminary ? "~" : ""):" + parts.joined(separator: "/")
    }

    /// The hover detail of one limit row: the same panel as a Claude limit. With the provider's `spec` and a
    /// window the collector split, the panel tells this Mac, others and the unsplit part apart.
    public static func detail(
        kind: UsagePanelState.WindowKind,
        window: UsagePanelState.Window,
        block: UsageProviderBlock,
        now: Date,
        width: CGFloat = UsageProviderPage.defaultDetailWidth,
        spec: UsageProviderSpec? = nil,
        title: String? = nil) -> UsageLimitDetailPanelView
    {
        UsageLimitDetailPanelView(
            account: block.account,
            kind: kind,
            window: window,
            now: now,
            width: width,
            sessionsLeft: block.sessionsLeft(for: kind, now: now),
            title: title,
            sources: spec?.sources(for: window, block: block) ?? .single,
            sessionsNote: block.sessionsMeasuringSentence(for: kind, now: now))
    }

    /// What is estimated, short enough for the footer's one line: "Beta · dollars at OpenAI API prices".
    static func footnote(_ block: UsageProviderBlock, spec: UsageProviderSpec) -> String {
        (block.beta ? "Beta · " : "") + "dollars at \(spec.prices)"
    }
}

// MARK: - Spend

/// Today, 7 days and a period; spend per day stacked by model; models. The same parts as Claude's Spend
/// (`UsageSpendHeader`, `UsagePeriodStack`, `UsageSpendDayChart`, `UsageModelRows`): every offered period is
/// laid out once and the switch only changes which layer is visible. The period is the menu-wide choice
/// (`UsagePanelSelection`); a period this history does not reach shows the longest one it has.
public struct UsageProviderSpendView: View {
    let spend: UsageProviderSpend
    let spec: UsageProviderSpec
    let width: CGFloat
    let chartID: String

    /// `chartID` defaults to `spec.spendChartID`: the id the page's day panel (`chartDayDetail`) is built for.
    public init(spend: UsageProviderSpend, spec: UsageProviderSpec, width: CGFloat, chartID: String? = nil) {
        self.spend = spend
        self.spec = spec
        self.width = width
        self.chartID = chartID ?? spec.spendChartID
    }

    public var body: some View {
        let spend = self.spend
        let chartID = self.chartID
        VStack(alignment: .leading, spacing: 9) {
            if spend.hasSpend {
                UsageSpendHeader(
                    labels: UsageSpendHeader.labels(prices: self.spec.prices, hasSwitch: spend.offered.count > 1),
                    offered: spend.offered,
                    today: spend.today,
                    week: spend.week,
                    periods: Dictionary(uniqueKeysWithValues: spend.offered.map { ($0, spend[$0].whole) }),
                    customSummary: { spend.customSummary(for: $0) })
                UsagePeriodStack(
                    offered: spend.offered,
                    customLayer: { range in
                        UsageProviderPeriodLayer(data: spend.period(range: range), chartID: chartID)
                    }) { period in
                    UsageProviderPeriodLayer(data: spend[period], chartID: chartID)
                }
            } else {
                Text("Spend")
                    .font(.system(size: 12.5, weight: .semibold))
                UsageNote(text: "No \(self.spec.name) calls recorded on this Mac yet.")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(width: self.width, alignment: .leading)
    }
}

/// One period: chart and model rows. Every period has the same number of rows (its own leading models and
/// "Other"), and the Other note is one line, so all layers have one height and a switch never changes the menu.
struct UsageProviderPeriodLayer: View, Equatable {
    let data: UsageProviderSpend.Period
    let chartID: String

    /// Provider model names ("Hydrogen", "Auto Review") are longer than Claude's.
    static let nameWidth: CGFloat = 66

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            UsageSpendDayChart(data: self.data.chart, chartID: self.chartID, plotHeight: UsageProviderPage.chartHeight)
            UsageModelRows(
                title: self.data.range.map { "By model · \($0.dayCount) days" } ?? "By model · \(self.data.period.short)",
                lines: self.data.rows,
                total: self.data.whole.usd,
                nameWidth: Self.nameWidth,
                notes: (0...self.data.otherMembers.count).reversed().compactMap { self.data.otherNote(naming: $0) })
        }
    }
}
