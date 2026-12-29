import Foundation

/// Client-side state classification for one chat thread. These are
/// derived purely from existing server events, history responses and
/// socket liveness — the server is never asked for new fields.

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
