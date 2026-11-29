import SwiftUI

extension UsageOverviewRecent {
    typealias Timeline = UsagePanelState.OverviewTimeline

    /// One total per grid point. The account keys are in the same order as in the timeline.
    struct ProviderLine: Equatable, Identifiable, Sendable {
        let kind: UsageOverviewProviderKind
        let accountKeys: [String]
        let values: [Double]

        var id: UsageOverviewProviderKind {
            self.kind
        }

        func value(at index: Int) -> Double? {
            guard !self.values.isEmpty else { return nil }
            return self.values[min(self.values.count - 1, max(0, index))]
        }
    }

    static func providerLines(
        unit: UsageOverviewRecentUnit, range: Timeline.Range, entries: [Timeline.Entry]) -> [ProviderLine]
    {
        var seen = Set<String>()
        let accounts = entries.filter { seen.insert($0.key).inserted }
        return UsageOverviewProviderKind.allCases.compactMap { kind in
            let matched = accounts.filter { $0.provider == kind.rawValue && range.accounts[$0.key] != nil }
            let series = matched.compactMap { range.accounts[$0.key] }
            let accountsHaveData = matched.contains { entry in
                guard let series = range.accounts[entry.key] else { return false }
                switch unit {
                case .usd:
                    return series.usdYou.contains { $0 != nil } || series.usdOthers?.contains { $0 != nil } == true
                case .quotas:
                    // The initial zero is synthetic. Look for an actual quota reading or observed usage.
                    return (entry.quotaThrough ?? -.infinity) >= range.from && series.quota.contains { $0 != nil }
                        || series.quota.dropFirst().contains { sample in
                            sample.map { $0.total > 0 || !$0.flags.contains(.gap) } ?? false
                        }
                }
            }
            let last = range.count - 1
            guard accountsHaveData || (unit == .usd && range.unattributedUsd(for: kind, at: last) > 0)
            else { return nil }
            let values = (0...last).map { index in
                let unassigned = unit == .usd ? range.unattributedUsd(for: kind, at: index) : 0
                return series.reduce(unassigned) { total, account in
                    total + (unit.providerValue(in: account, at: index) ?? 0)
                }
            }
            return ProviderLine(kind: kind, accountKeys: matched.map(\.key), values: values)
        }
    }
}

extension UsageOverviewRecent.Layer {
    /// A legacy summary only has a combined dollar figure for this spend. It cannot be added to any curve.
    func unmappedLocalUSD(in range: UsageOverviewRecent.Timeline.Range, at index: Int) -> Double {
        let keys = Set(self.providerLines.flatMap(\.accountKeys))
        let accounted = keys.reduce(0.0) { total, key in
            total + (range.accounts[key]?.usdYou(at: index) ?? 0)
        }
        let unassigned = self.providerLines.reduce(0.0) { total, line in
            total + range.unattributedUsd(for: line.kind, at: index)
        }
        return max(0, (range.combined.usdYou(at: index) ?? 0) - accounted - unassigned)
    }
}

extension UsageOverviewRecentUnit {
    var providerCaption: String {
        switch self {
        case .usd: "This Mac + estimated others"
        case .quotas: "All accounts’ weekly limits used"
        }
    }

    func providerValue(in series: UsageOverviewRecent.Timeline.Series?, at index: Int) -> Double? {
        switch self {
        case .usd:
            let local = series?.usdYou(at: index)
            let others = series?.usdOthers(at: index)
            guard local != nil || others != nil else { return nil }
            return (local ?? 0) + (others ?? 0)
        case .quotas:
            return series?.sample(at: index).map { $0.total / 100 }
        }
    }

    func providerText(_ value: Double?, withUnit: Bool = true) -> String {
        guard let value else { return "—" }
        switch self {
        case .usd: return "≈" + UsageFormat.usd(value)
        case .quotas: return withUnit ? UsageOverviewRecent.limits(value) : UsageOverviewRecent.number(value)
        }
    }
}

/// The resting legend shows the end of the range. Only the visible legend listens for hover.
struct UsageOverviewRecentProviderLegend: View {
    let layer: UsageOverviewRecent.Layer
    @Environment(\.usageChartLayerShown) private var shown
    @Environment(\.usagePreviewHoveredRecent) private var previewIndex

    var body: some View {
        if self.shown {
            LiveLegend(layer: self.layer, previewIndex: self.previewIndex)
        } else {
            Legend(layer: self.layer, index: nil)
        }
    }

    private struct LiveLegend: View {
        let layer: UsageOverviewRecent.Layer
        let previewIndex: Int?
        @ObservedObject private var focus = UsageDayFocus.shared

        var body: some View {
            Legend(
                layer: self.layer,
                index: UsageOverviewRecent.hoveredIndex(focus: self.focus, shown: true) ?? self.previewIndex)
        }
    }

    private struct Legend: View {
        let layer: UsageOverviewRecent.Layer
        let index: Int?

        var body: some View {
            let count = self.layer.providerLines.first?.values.count ?? 0
            let index = min(max(0, self.index ?? count - 1), max(0, count - 1))
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(self.layer.providerLines) { series in
                        VStack(alignment: .leading, spacing: 2) {
                            Label {
                                Text(series.kind.title)
                            } icon: {
                                Circle().fill(series.kind.color).frame(width: 7, height: 7)
                            }
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            Text(self.layer.unit.providerText(series.value(at: index)))
                                .font(.system(size: 15, weight: .semibold))
                                .monospacedDigit()
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(height: UsageOverviewRecentLayerView.tileHeight, alignment: .center)
                Text(self.caption(index: index, count: count))
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(height: UsageOverviewRecentLayerView.hintHeight)
            }
        }

        private func caption(index: Int, count: Int) -> String {
            guard count > 0 else { return "No provider data for this range yet." }
            let base = self.layer.providerUsesSqrtScale
                ? self.layer.unit.providerCaption + " · √ scale"
                : self.layer.unit.providerCaption
            guard self.index != nil else { return base }
            let time = self.layer.from + Double(index) * self.layer.stepSec
            return self.layer.span.timeLabel(time) + " · " + base
        }
    }
}

struct UsageOverviewRecentProviderDetail: View {
    let recent: UsageOverviewRecent
    let range: UsageOverviewRecent.Timeline.Range
    let layer: UsageOverviewRecent.Layer
    let index: Int

    var body: some View {
        let unit = self.layer.unit
        let span = self.layer.span
        let endIndex = max(0, self.range.count - 1)
        let unmapped = unit == .usd ? self.layer.unmappedLocalUSD(in: self.range, at: self.index) : 0
        let showsUnmapped = unit == .usd && self.layer.unmappedLocalUSD(in: self.range, at: endIndex) >= 0.005
        let showsBoundary = self.range.combined.quota.contains { $0?.flags.contains(.boundary) == true }
        let hasExcludedDollars = unit == .usd && (
            !self.range.combined.unratedAccounts.isEmpty || (self.range.combined.totalUnknownQuota ?? 0) >= 0.005)
        VStack(alignment: .leading, spacing: 10) {
            UsagePanelTitle(
                title: "Providers · \(span.timeLabel(self.range.time(at: self.index)))",
                subtitle: "\(unit.providerCaption) since \(span.timeLabel(self.range.from)).")
            if self.layer.providerLines.isEmpty {
                Text("No provider data for this range yet.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            ForEach(self.layer.providerLines) { line in
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    self.detailRow(
                        line.kind.title, unit.providerText(line.value(at: self.index)),
                        kind: line.kind)
                    let showsUnassigned = unit == .usd
                        && self.range.unattributedUsd(for: line.kind, at: endIndex) >= 0.005
                    let singleNamedAfterProvider = line.accountKeys.count == 1
                        && !showsUnassigned
                        && (self.recent.account(line.accountKeys[0])?.isNamedAfterProvider == true)
                    if !singleNamedAfterProvider {
                        ForEach(line.accountKeys, id: \.self) { key in
                            if let account = self.recent.account(key) {
                                let series = self.range.accounts[key]
                                let showValue = unit == .usd || UsageOverviewRecentPanelView.hasReading(
                                    series?.sample(at: self.index), quotaThrough: account.quotaThrough,
                                    from: self.range.from)
                                self.detailRow(
                                    account.name,
                                    unit.providerText(showValue ? unit.providerValue(in: series, at: self.index) : nil))
                            }
                        }
                    }
                    if showsUnassigned {
                        let unassigned = self.range.unattributedUsd(for: line.kind, at: self.index)
                        self.detailRow("This Mac · no account", UsageFormat.usd(unassigned))
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                if unit == .usd {
                    Text("Others’ dollars are estimated where a rate and attribution are available.")
                    if hasExcludedDollars {
                        Text("Unrated accounts and unsplit quota are excluded from others’ dollars.")
                    }
                    if showsUnmapped {
                        Text("\(UsageFormat.usd(unmapped)) from this Mac has no provider in this snapshot.")
                    }
                } else {
                    Text("1 limit is 100% of one account’s weekly quota. Totals include usage that is still unsplit.")
                }
                if !self.layer.providerLines.isEmpty,
                   !(self.recent.timeline?.partialProviders ?? []).isEmpty
                {
                    Text("The collector has partial coverage in this snapshot.")
                }
                if showsBoundary {
                    Text("Quota use spanning the start of this range is excluded.")
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func detailRow(_ title: String, _ value: String, kind: UsageOverviewProviderKind? = nil) -> some View {
        HStack(spacing: 6) {
            if let kind {
                Circle().fill(kind.color).frame(width: 7, height: 7)
            }
            Text(title)
                .foregroundStyle(kind == nil ? .secondary : .primary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(value)
                .monospacedDigit()
                .fixedSize()
        }
        .padding(.leading, kind == nil ? 13 : 0)
        .font(.system(size: kind == nil ? 10.5 : 11.5, weight: kind == nil ? .regular : .semibold))
        .accessibilityElement(children: .combine)
    }
}
