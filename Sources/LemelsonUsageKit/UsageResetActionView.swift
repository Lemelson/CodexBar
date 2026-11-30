import AppKit
import SwiftUI

@MainActor
struct UsageResetActionSection {
    let kinds: [UsageResetKind]
    let actions: UsageResetActions
    var ledgerKey: String?
    var measuredAt: Double?
}

@MainActor
struct UsageResetActionView: View {
    let section: UsageResetActionSection
    var phase: UsageResetConfirmation.Phase = .ready
    var arm: ((UsageResetKind) -> Void)?
    var cancel: (() -> Void)?
    var confirm: ((UsageResetConfirmation.Arm) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            switch self.section.actions {
            case let .unavailable(reason):
                self.note(reason, style: AnyShapeStyle(.secondary))
            case let .available(account, _, _):
                switch self.phase {
                case .ready:
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(self.section.kinds, id: \.self) { kind in
                            self.button(kind.label) { self.arm?(kind) }
                        }
                    }
                case let .armed(arm):
                    VStack(alignment: .leading, spacing: 8) {
                        Text(arm.kind.prompt(for: account))
                            .font(.system(size: 11, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            self.button("Cancel") { self.cancel?() }
                            Spacer(minLength: 20)
                            self.button("Confirm reset", destructive: true) { self.confirm?(arm) }
                        }
                    }
                    .padding(8)
                    .background(UsagePalette.paceBad.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                case .resetting:
                    self.note("Resetting…", style: AnyShapeStyle(.secondary))
                case .finished(.success):
                    self.note("Limit reset — refreshing…", style: AnyShapeStyle(UsagePalette.paceGood))
                case let .finished(.failure(reason)):
                    self.note("Reset failed: \(reason)", style: AnyShapeStyle(UsagePalette.paceBad))
                case .finished(.unconfirmed):
                    self.note(
                        "Reset unconfirmed. Check your limits before trying again.",
                        style: AnyShapeStyle(UsagePalette.paceBad))
                }
            }
        }
    }

    private func note(_ title: String, style: AnyShapeStyle) -> some View {
        Text(title)
            .font(.system(size: 11))
            .foregroundStyle(style)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ title: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        let ink = destructive ? AnyShapeStyle(UsagePalette.paceBad) : AnyShapeStyle(.primary)
        return Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(
                destructive ? UsagePalette.paceBad.opacity(0.18) : Color.primary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 5))
            .overlay {
                // The preview has no callbacks. AppKit supplies hit testing and accessibility in the menu.
                if self.arm != nil {
                    UsageResetPressCapture(title: title, action: action)
                }
            }
    }
}

private struct UsageResetPressCapture: NSViewRepresentable {
    let title: String
    let action: () -> Void

    func makeNSView(context _: Context) -> UsageResetPressButton {
        let button = UsageResetPressButton()
        button.isBordered = false
        button.title = ""
        return button
    }

    func updateNSView(_ button: UsageResetPressButton, context _: Context) {
        button.setAccessibilityLabel(self.title)
        button.onPress = self.action
    }
}

/// NSMenu forwards the down and up events individually. Do not start NSButton's nested tracking loop.
private final class UsageResetPressButton: NSButton {
    var onPress: (() -> Void)?
    private var pressed = false

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        self.pressed = event.clickCount == 1 && self.bounds.contains(self.convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        if !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) { self.pressed = false }
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = self.pressed
        self.pressed = false
        guard pressed, event.clickCount == 1,
              self.bounds.contains(self.convert(event.locationInWindow, from: nil))
        else { return }
        self.onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onPress = self.onPress else { return false }
        onPress()
        return true
    }
}

final class UsageResetFactHostingView: NSHostingView<UsageLimitCardFactDetail>, UsageHoverActivatable {
    private let detail: UsageLimitCardFactDetail
    private let confirmation: UsageResetConfirmation
    private var renderedPhase: UsageResetConfirmation.Phase?

    required init(rootView: UsageLimitCardFactDetail) {
        self.detail = rootView
        self.confirmation = UsageResetConfirmation(
            gate: .shared,
            ledgerKey: rootView.resetSection?.ledgerKey,
            measuredAt: rootView.resetSection?.measuredAt)
        super.init(rootView: rootView)
        self.render()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    var keepsHoverContentDuringRefresh: Bool {
        self.confirmation.phase != .ready
    }

    func setHoverActive(_ active: Bool) {
        let oldPhase = self.confirmation.phase
        self.confirmation.setActive(active)
        if oldPhase != self.confirmation.phase || self.renderedPhase != self.confirmation.phase {
            self.render()
        }
    }

    private func render() {
        self.renderedPhase = self.confirmation.phase
        var detail = self.detail
        if let section = detail.resetSection {
            detail.resetContent = UsageResetActionView(
                section: section,
                phase: self.confirmation.phase,
                arm: { [weak self] kind in
                    self?.confirmation.arm(kind)
                    self?.render()
                },
                cancel: { [weak self] in
                    self?.confirmation.cancel()
                    self?.render()
                },
                confirm: { [weak self] arm in self?.confirm(arm) })
        }
        self.rootView = detail
        let fitting = self.fittingSize
        self.setFrameSize(NSSize(width: detail.width, height: ceil(fitting.height)))
        self.layoutSubtreeIfNeeded()
    }

    private func confirm(_ arm: UsageResetConfirmation.Arm) {
        guard case let .available(_, redeem, onCompletion) = self.detail.resetSection?.actions else { return }
        self.confirmation.confirm(
            arm,
            redeem: redeem,
            render: { [weak self] in self?.render() },
            onCompletion: onCompletion)
    }
}
