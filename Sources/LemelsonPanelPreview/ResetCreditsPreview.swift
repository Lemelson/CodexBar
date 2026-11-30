import Foundation
import LemelsonUsageKit
import SwiftUI

/// A render-only fixture. The preview passes no callbacks to the fact views and never loads live state.
struct ResetCreditsPreview: View {
    let now: Date
    let width: CGFloat

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            let codex = UsageCodexFacts.extras(
                creditsLeft: nil,
                creditsNote: nil,
                resetCredits: [self.now.addingTimeInterval(20 * 3600), nil],
                now: self.now,
                detailWidth: self.width,
                resetActions: .available(account: "Account A", redeem: { _ in .failure("Preview") }))
            self.panel("Codex", detail: codex.first?.detail)
            self.panel("Claude", detail: self.claudeDetail)
        }
    }

    private var claudeDetail: (@MainActor () -> AnyView)? {
        let json = """
        {"uuid":"synthetic-b","name":"Account B","short":"Account B","resetCredits":{"credits":[
            {"kind":"full","expiresAt":\(self.now.timeIntervalSince1970 + 5 * 86400)},
            {"kind":"fable","expiresAt":\(self.now.timeIntervalSince1970 + 27 * 86400)}
        ]}}
        """
        guard let account = try? JSONDecoder().decode(UsagePanelState.Account.self, from: Data(json.utf8)) else {
            return nil
        }
        return UsageClaudeFacts.extras(
            for: account,
            now: self.now,
            detailWidth: self.width,
            resetActions: .available(account: "Account B", redeem: { _ in .failure("Preview") })).first?.detail
    }

    private func panel(_ provider: String, detail: (@MainActor () -> AnyView)?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(provider)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 2)
            detail?()
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
        }
    }
}
