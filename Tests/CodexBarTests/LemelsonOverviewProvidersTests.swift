import AppKit
import Foundation
import SwiftUI
import Testing
@testable import LemelsonUsageKit

@Suite @MainActor
struct LemelsonOverviewProvidersTests {
    private typealias Fixtures = LemelsonSplitFixtures

    @Test
    func `provider curves aggregate attributed accounts and local spend with no account`() throws {
        var timeline = Fixtures.timeline()
        var ranges = try #require(timeline["ranges"] as? [String: [String: Any]])
        var day = try #require(ranges["24h"])
        day["unattributedUsdByProvider"] = ["codex": [0, 0, 0, 0, 7]]
        for span in UsageOverviewRecentSpan.allCases {
            ranges[span.rawValue] = day
        }
        timeline["ranges"] = ranges
        let recent = try UsageOverviewRecent(state: Fixtures.overviewState(timeline: timeline))

        for span in UsageOverviewRecentSpan.allCases {
            let dollars = try #require(recent.layer(span, .usd))
            #expect(dollars.providerLines.map(\.kind) == [.claude, .codex, .antigravity])
            #expect(dollars.providerLines.compactMap { $0.value(at: 4) } == [230, 19, 100])
            #expect(dollars.providerLines.compactMap { $0.value(at: 2) } == [115, 6, 50])
            #expect(dollars.providerTop >= 230)
            #expect(dollars.providerLines[1].accountKeys == Array(Fixtures.timelineKeys[2...3]))

            let quotas = try #require(recent.layer(span, .quotas))
            let totals = quotas.providerLines.compactMap { $0.value(at: 4) }
            #expect(totals.count == 3)
            for (total, expected) in zip(totals, [0.23, 0.13, 0.60]) {
                #expect(abs(total - expected) < 1e-10)
            }
            #expect(quotas.providerLines[2].value(at: 2) == 0.30)
        }
    }

    @Test
    func `older snapshots leave unmapped spend outside provider totals`() throws {
        var timeline = Fixtures.timeline()
        var ranges = try #require(timeline["ranges"] as? [String: [String: Any]])
        var day = try #require(ranges["24h"])
        var combined = try #require(day["combined"] as? [String: Any])
        combined["usdYou"] = [0, 31, 62, 93, 129]
        day["combined"] = combined
        ranges["24h"] = day
        timeline["ranges"] = ranges
        let recent = try UsageOverviewRecent(state: Fixtures.overviewState(timeline: timeline))
        let range = try #require(recent.timeline?.range("24h"))
        let layer = try #require(recent.layer(.h24, .usd))
        #expect(layer.providerLines.compactMap { $0.value(at: 4) } == [230, 12, 100])
        #expect(layer.unmappedLocalUSD(in: range, at: 4) == 5)
        #expect(layer.unmappedLocalUSD(in: range, at: 0) == 0)
        #expect(layer.providerLines[0].value(at: 99) == 230)
    }

    @Test(arguments: [310.0, 270.0])
    func `native control rows and natural contents fit the narrow menu`(menuWidth: Double) throws {
        _ = NSApplication.shared
        let width = CGFloat(menuWidth)
        let contentWidth = width - 40
        let recent = try UsageOverviewRecent(state: Fixtures.overviewState())
        let row = UsageOverviewRecentView(recent: recent, width: width)
        let defaults = Fixtures.defaults()
        let selection = UsageOverviewSelection(defaults: defaults)

        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: appearanceName))
            appearance.performAsCurrentDrawingAppearance {
                for viewMode in UsageOverviewRecentMode.allCases {
                    selection.recentMode = viewMode
                    let host = NSHostingView(rootView: row.content(selection: selection).frame(width: width))
                    host.appearance = appearance
                    let size = host.fittingSize
                    host.frame = NSRect(origin: .zero, size: size)
                    let window = NSWindow(
                        contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
                    window.appearance = appearance
                    window.contentView = host
                    host.layoutSubtreeIfNeeded()
                    #expect(size.width == width)
                    #expect(size.height <= UsageOverviewRecentView.height)
                    let controls = Self.controls(in: host)
                    #expect(controls.count == 3)
                    let byRow = Dictionary(grouping: controls) { control in
                        host.convert(control.bounds, from: control).midY.rounded()
                    }
                    let combinedControlWidth = controls.filter { $0.segmentCount == 2 }
                        .reduce(CGFloat(8)) { $0 + $1.fittingSize.width }
                    #expect(byRow.count == (combinedControlWidth <= contentWidth ? 2 : 3))
                    for (position, rowControls) in byRow {
                        let frames = rowControls.map { host.convert($0.bounds, from: $0) }
                        let occupied = frames.reduce(CGRect.null) { $0.union($1) }
                        #expect(occupied.minX >= 19.5)
                        #expect(occupied.maxX <= width - 19.5)
                        let fitting = rowControls.reduce(CGFloat.zero) { $0 + $1.fittingSize.width }
                        if menuWidth == 310 || rowControls.allSatisfy({ $0.segmentCount == 2 }) {
                            #expect(fitting <= contentWidth)
                        }
                        print("Recent controls \(appearanceName.rawValue), menu \(width), row \(position): "
                            + "\(fitting) pt fitting, \(occupied.width) pt occupied; content \(size.height) pt")
                        for (control, frame) in zip(rowControls, frames) {
                            #expect(frame.height >= control.fittingSize.height - 0.5)
                        }
                    }
                    let spanControl = controls.first { $0.segmentCount == 5 }
                    #expect(spanControl?.frame.width == contentWidth)
                    #expect(spanControl?.segmentDistribution == .fillEqually)
                    let occupied = controls.map { host.convert($0.bounds, from: $0) }
                        .reduce(CGRect.null) { $0.union($1) }
                    #expect(occupied.minY >= 0 && occupied.maxY <= size.height)
                    let spaceBelow = host.isFlipped ? size.height - occupied.maxY : occupied.minY
                    let legendAndPlot = UsageOverviewRecentLayerView.tileHeight + UsageOverviewRecentLayerView
                        .hintHeight
                        + UsageOverviewRecentGeometry.height + 4 * 5
                    #expect(spaceBelow >= legendAndPlot - 0.5)
                    if viewMode == .split,
                       let modeControl = controls.first(where: { $0.label(forSegment: 1) == "Providers" }),
                       let action = modeControl.action
                    {
                        modeControl.selectedSegment = 1
                        #expect(NSApp.sendAction(action, to: modeControl.target, from: modeControl))
                        #expect(selection.recentMode == .providers)
                    }
                }
            }
        }
    }

    @Test(arguments: UsageOverviewRecentUnit.allCases)
    func `provider chart and detail render the selected sample`(unit: UsageOverviewRecentUnit) throws {
        let recent = try UsageOverviewRecent(state: Fixtures.overviewState())
        let layer = try #require(recent.layer(.h24, unit))
        let range = try #require(recent.timeline?.range("24h"))
        let plot = UsageOverviewRecentGeometry(
            size: CGSize(width: 270, height: UsageOverviewRecentGeometry.height), layer: layer, mode: .providers)
        let index = try #require(plot.index(atX: plot.x(2)))
        #expect(index == 2)

        let chart = UsageOverviewRecentLayerView(layer: layer, mode: .providers).frame(width: 270)
        let resting = try #require(Self.pixels(chart))
        let hovered = try #require(Self.pixels(chart.environment(\.usagePreviewHoveredRecent, index)))
        #expect(resting != hovered)

        let hoverPanel = UsageOverviewRecentProviderDetail(recent: recent, range: range, layer: layer, index: index)
            .frame(width: 310)
        let endPanel = UsageOverviewRecentProviderDetail(recent: recent, range: range, layer: layer, index: 4)
            .frame(width: 310)
        let hoverPixels = try #require(Self.pixels(hoverPanel))
        let endPixels = try #require(Self.pixels(endPanel))
        #expect(hoverPixels != endPixels)

        let account = try #require(range.accounts[Fixtures.timelineKeys[4]])
        if unit == .usd {
            #expect(unit.providerText(unit.providerValue(in: account, at: index)) == "≈$50")
        } else {
            #expect(unit.providerText(unit.providerValue(in: account, at: index)) == "0.30 limits")
        }
    }

    @Test
    func `a provider with only an initialized quota baseline has no quota line`() throws {
        var timeline = Fixtures.timeline()
        var ranges = try #require(timeline["ranges"] as? [String: [String: Any]])
        var day = try #require(ranges["24h"])
        var accounts = try #require(day["accounts"] as? [String: [String: Any]])
        let key = Fixtures.timelineKeys[4]
        accounts[key]?["quota"] = [[0, 0, 0, 0], [0, 0, 0, 1]]
        day["accounts"] = accounts
        ranges["24h"] = day
        timeline["ranges"] = ranges
        var entries = try #require(timeline["accounts"] as? [[String: Any]])
        entries[4]["quotaThrough"] = nil
        timeline["accounts"] = entries
        let recent = try UsageOverviewRecent(state: Fixtures.overviewState(timeline: timeline))
        #expect(recent.layer(.h24, .usd)?.providerLines.map(\.kind) == [.claude, .codex, .antigravity])
        #expect(recent.layer(.h24, .quotas)?.providerLines.map(\.kind) == [.claude, .codex])
    }

    private static func pixels(_ content: some View) -> Data? {
        let renderer = ImageRenderer(content: content.environment(\.colorScheme, .light))
        guard let pixels = renderer.cgImage?.dataProvider?.data else { return nil }
        return pixels as Data
    }

    @Test
    func `recent chart mode is stored independently of Spend`() {
        let defaults = Fixtures.defaults()
        let selection = UsageOverviewSelection(defaults: defaults)
        #expect(selection.recentMode == .split)
        selection.recentMode = .providers
        #expect(UsageOverviewSelection(defaults: defaults).recentMode == .providers)
        #expect(UsageOverviewSelection(defaults: defaults).breakdown == .providers)
        defaults.set("unknown", forKey: UsageOverviewSelection.recentModeKey)
        #expect(UsageOverviewSelection(defaults: defaults).recentMode == .split)
    }

    private static func controls(in view: NSView) -> [NSSegmentedControl] {
        if let control = view as? NSSegmentedControl { return [control] }
        return view.subviews.flatMap { self.controls(in: $0) }
    }
}
