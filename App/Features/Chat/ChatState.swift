import Foundation

/// Client-side state classification for one chat thread. These are
/// derived purely from existing server events, history responses and
/// socket liveness — the server is never asked for new fields.

/// Older servers may only echo text, without a client-generated ID.
struct PendingUserEcho {
    let localID: String
    let text: String

    func matches(content: String, clientID: String?, serverID: String?) -> Bool {
        if let clientID, !clientID.isEmpty { return clientID == localID }
        if serverID == localID { return true }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed == content.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// WebSocket connection phase.
enum ChatConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case reconnecting
    case failed
}

/// Agent turn phase for the open thread. `done` never ends a turn;
/// only `turn.ended` or an inactive `turn_status` returns to idle.
enum ChatTurnState: Equatable {
    case idle
    case starting
    case running
    case waitingApproval
    case cancelling
    case failed

    /// Pure derivation so the mapping is unit-testable without a socket.
    nonisolated static func derive(
        isBusy: Bool,
        hasPendingHitl: Bool,
        isCancelling: Bool,
        turnHadError: Bool,
        hasStreamedContent: Bool
    ) -> ChatTurnState {
        if hasPendingHitl {
            return .waitingApproval
        }
        if isCancelling && isBusy {
            return .cancelling
        }
        if isBusy {
            return hasStreamedContent ? .running : .starting
        }
        return turnHadError ? .failed : .idle
    }
}

/// Delivery state of one local user message.
enum MessageSendState: Equatable {
    case queued
    case sending
    case sent
    case failed
}

/// Draft persistence keys: one draft per (agent, thread), stored in
/// UserDefaults so it survives thread switches, backgrounding and
/// app termination. Pure key building, unit-tested.
enum DraftStore {
    nonisolated static func key(agentId: String, threadId: String) -> String {
        "draft." + agentId + "." + threadId
    }
}

/// Smart-scroll decision: follow new content only while the reader
/// is at (or near) the bottom, or when the new message is their own.
/// Prepending older history never yanks the scroll position.
enum ChatScrollPolicy {
    nonisolated static func shouldFollow(
        isNearBottom: Bool,
        lastMessageIsOwn: Bool,
        prependedHistory: Bool
    ) -> Bool {
        if prependedHistory {
            return false
        }
        return isNearBottom || lastMessageIsOwn
    }
}

/// Tool-argument display: `tool_call_chunk` args are partial JSON
/// deltas. Only a complete, parseable JSON value is pretty-printed;
/// anything else is shown verbatim and flagged as still generating,
/// never presented as final parameters.
enum ToolArgsFormatter {
    nonisolated static func isCompleteJSON(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              (try? JSONSerialization.jsonObject(with: data)) != nil else {
            return false
        }
        return true
    }

    nonisolated static func displayText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.prettyPrinted, .sortedKeys]
              ),
              let string = String(data: pretty, encoding: .utf8) else {
            return text
        }
        return string
    }
}

/// Stop-turn escalation ladder. Pressing stop sends WS `cancel` +
/// HTTP `POST …/cancel` immediately; if no `turn.ended` / inactive
/// `turn_status` confirms within these windows the client first
/// re-subscribes (3 s, with a history sync), then re-sends both
/// cancels (8 s), then stops pretending: at 15 s `isCancelling`
/// clears and the UI offers retry-stop / local force-unlock instead
/// of spinning forever. Pure timing logic, unit-tested.
enum CancelEscalation {
    static let resubscribeAfter: TimeInterval = 3
    static let retryCancelAfter: TimeInterval = 8
    static let giveUpAfter: TimeInterval = 15

    enum Step: Equatable {
        case resubscribe
        case retryCancel
        case giveUp
    }

    /// The next ladder step due at `elapsed` seconds after stop was
    /// pressed, given which steps already ran. Nil when nothing is
    /// due yet, the turn already confirmed idle, or the ladder has
    /// finished (the UI is then in the unconfirmed state, where the
    /// user — not a timer — decides what happens next).
    nonisolated static func dueStep(
        elapsed: TimeInterval,
        isBusy: Bool,
        isCancelling: Bool,
        resubscribed: Bool,
        retried: Bool
    ) -> Step? {
        guard isBusy, isCancelling else { return nil }
        if elapsed >= giveUpAfter {
            return .giveUp
        }
        if elapsed >= retryCancelAfter, !retried {
            return .retryCancel
        }
        if elapsed >= resubscribeAfter, !resubscribed {
            return .resubscribe
        }
        return nil
    }
}

/// Stall watchdog: a busy turn that produces no frame (token, tool,
/// state) for `threshold` seconds is probably stuck server-side.
/// The client only surfaces it — it never declares the turn over
/// and never resends anything on its own.
enum TurnWatchdog {
    static let threshold: TimeInterval = 120

    nonisolated static func isStalled(
        isBusy: Bool,
        hasPendingHitl: Bool,
        lastFrameAt: Date,
        now: Date
    ) -> Bool {
        guard isBusy, !hasPendingHitl else { return false }
        return now.timeIntervalSince(lastFrameAt) >= threshold
    }
}

/// Local send-queue gate. After a force-unlock the queue must not
/// drain on its own: the server may still be running the old turn,
/// and auto-sending would submit a second turn into it. The queue
/// releases only when the user explicitly confirms, or a
/// `turn_status` inactive / `turn.ended` proves the thread idle.
enum QueueGate {
    nonisolated static func canDrain(
        isBusy: Bool,
        hasPendingHitl: Bool,
        isAnsweringHitl: Bool,
        heldAfterForceUnlock: Bool
    ) -> Bool {
        !isBusy && !hasPendingHitl && !isAnsweringHitl
            && !heldAfterForceUnlock
    }
}
