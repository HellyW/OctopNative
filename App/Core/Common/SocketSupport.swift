import Foundation

/// Shared WebSocket discipline for the chat and session sockets:
/// application-level ping cadence and exponential-backoff reconnect.
/// The realtime voice client keeps its own policy (idle-close and
/// drop limits are call semantics, not transport), but reads the
/// same backoff curve.
enum SocketReconnectPolicy {
    static let heartbeatNanoseconds: UInt64 = 25_000_000_000
    static let maxDelaySeconds: Double = 30
    /// Half-open watchdog: after this long with no inbound frame on a
    /// "connected" socket, the link is presumed dead and torn down.
    /// `send` can succeed into a kernel buffer of a dead peer (NAT
    /// timeout, silent server drop), so an unanswered ping is the
    /// only reliable signal. Three heartbeat periods — streaming
    /// turns refresh `lastInboundAt` constantly, idle threads simply
    /// reconnect + resync, which is idempotent.
    static let watchdogSeconds: TimeInterval = 75

    static func isSilent(since lastInbound: Date, now: Date) -> Bool {
        now.timeIntervalSince(lastInbound) >= watchdogSeconds
    }

    /// Delay before reconnect attempt `attempt` (1-based): 1, 2, 4,
    /// 8, 16, then capped at 30 s — identical to the previous
    /// per-socket formulas.
    static func delaySeconds(attempt: Int) -> Double {
        min(maxDelaySeconds, pow(2.0, Double(min(max(attempt - 1, 0), 5))))
    }

    static func sleepNanoseconds(attempt: Int) -> UInt64 {
        UInt64(delaySeconds(attempt: attempt) * 1_000_000_000)
    }
}

enum WebSocketURL {
    /// Builds a ws/wss URL from the configured base URL (which may
    /// carry a sub-path prefix) plus an `/api/...` path and token.
    static func make(baseURL: URL, path: String, token: String) -> URL? {
        var components = URLComponents(string: baseURL.absoluteString + path)
        guard components != nil else { return nil }
        if components?.scheme == "https" {
            components?.scheme = "wss"
        } else if components?.scheme == "http" {
            components?.scheme = "ws"
        }
        components?.queryItems = [URLQueryItem(name: "token", value: token)]
        return components?.url
    }
}

extension Dictionary where Key == String, Value == Any {
    /// Tolerant JSON-object accessors: server frames are decoded
    /// field-by-field so unknown shapes degrade instead of failing.
    func jsonString(_ key: String) -> String? { self[key] as? String }
    func jsonBool(_ key: String) -> Bool? { self[key] as? Bool }
    func jsonDict(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
    func jsonDictArray(_ key: String) -> [[String: Any]]? { self[key] as? [[String: Any]] }
}
