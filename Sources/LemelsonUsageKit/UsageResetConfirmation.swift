import CoreFoundation
import Foundation

public enum UsageResetKind: String, CaseIterable, Sendable {
    case codex, full, weekly, fable, session

    var label: String {
        switch self {
        case .codex: "Reset limit…"
        case .full: "Reset full limit…"
        case .weekly: "Reset weekly limit…"
        case .fable: "Reset Fable limit…"
        case .session: "Reset session limit…"
        }
    }

    func prompt(for account: String) -> String {
        let credit = switch self {
        case .codex: "reset credit"
        case .full: "full reset"
        case .weekly: "weekly reset"
        case .fable: "Fable reset"
        case .session: "session reset"
        }
        return "Use 1 \(credit) on \(account)?"
    }
}

public enum UsageResetOutcome: Equatable, Sendable {
    case success
    case failure(String)
    case unconfirmed
}

@MainActor
public enum UsageResetActions {
    case unavailable(String)
    case available(
        account: String,
        redeem: @Sendable (UsageResetKind) async -> UsageResetOutcome,
        onCompletion: @MainActor (UsageResetOutcome) -> Void = { _ in })
}

@MainActor
final class UsageResetConfirmation {
    struct Arm: Equatable, Sendable {
        let kind: UsageResetKind
        let nonce = UUID()
    }

    enum Phase: Equatable {
        case ready
        case armed(Arm)
        case resetting
        case finished(UsageResetOutcome)
    }

    @MainActor
    final class Gate {
        struct Record: Equatable {
            let outcome: UsageResetOutcome
            let measuredAt: Double?
            let recordedAt: Date
        }

        static let shared = Gate()
        static let unconfirmedHoldSeconds: TimeInterval = 15 * 60
        var running = false
        private var unconfirmedByAccount: [String: Record] = [:]

        func activeUnconfirmed(for key: String, measuredAt: Double?, now: Date) -> Bool {
            guard let record = self.unconfirmedByAccount[key] else { return false }
            if now.timeIntervalSince(record.recordedAt) > Self.unconfirmedHoldSeconds {
                self.unconfirmedByAccount.removeValue(forKey: key)
                return false
            }
            if let current = measuredAt, let prior = record.measuredAt, current > prior {
                self.unconfirmedByAccount.removeValue(forKey: key)
                return false
            }
            return true
        }

        func record(outcome: UsageResetOutcome, for key: String?, measuredAt: Double?, now: Date) {
            guard let key else { return }
            switch outcome {
            case .unconfirmed:
                self.unconfirmedByAccount[key] = Record(outcome: .unconfirmed, measuredAt: measuredAt, recordedAt: now)
            case .success:
                self.unconfirmedByAccount.removeValue(forKey: key)
            case .failure:
                break
            }
        }
    }

    private let gate: Gate
    private let ledgerKey: String?
    private let measuredAt: Double?
    private(set) var phase: Phase = .ready
    private(set) var isActive = false

    init(gate: Gate, ledgerKey: String? = nil, measuredAt: Double? = nil, now: Date = Date()) {
        self.gate = gate
        self.ledgerKey = ledgerKey
        self.measuredAt = measuredAt
        if let ledgerKey, gate.activeUnconfirmed(for: ledgerKey, measuredAt: measuredAt, now: now) {
            self.phase = .finished(.unconfirmed)
        }
    }

    func setActive(_ active: Bool) {
        self.isActive = active
        if !active { self.cancel() }
    }

    func arm(_ kind: UsageResetKind) {
        guard self.isActive, self.phase == .ready, !self.gate.running else { return }
        self.phase = .armed(Arm(kind: kind))
    }

    func cancel() {
        guard case .armed = self.phase else { return }
        self.phase = .ready
    }

    @discardableResult
    func confirm(
        _ arm: Arm,
        redeem: @escaping @Sendable (UsageResetKind) async -> UsageResetOutcome,
        render: @escaping @MainActor () -> Void,
        onCompletion: @escaping @MainActor (UsageResetOutcome) -> Void) -> Task<Void, Never>?
    {
        guard self.isActive, self.phase == .armed(arm), !self.gate.running else { return nil }
        self.gate.running = true
        self.phase = .resetting
        render()
        return Task.detached {
            let outcome = await redeem(arm.kind)
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                // NSMenu tracks in a nested run loop. Deliver the result in its common modes as well.
                let runLoop = CFRunLoopGetMain()
                CFRunLoopPerformBlock(runLoop, RunLoop.Mode.common.rawValue as CFString) {
                    MainActor.assumeIsolated {
                        self.gate.running = false
                        self.gate.record(
                            outcome: outcome,
                            for: self.ledgerKey,
                            measuredAt: self.measuredAt,
                            now: Date())
                        self.phase = .finished(outcome)
                        render()
                        onCompletion(outcome)
                    }
                    continuation.resume()
                }
                CFRunLoopWakeUp(runLoop)
            }
        }
    }
}
