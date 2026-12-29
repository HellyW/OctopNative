import Foundation

/// Connect-apps capability probe — detection only, no tools.
///
/// Two server worlds exist (fork `device-protocol.ts`): official
/// Octop has no device presence, so `device_tools.register` is
/// ignored and a local manifest protocol would be needed; the
/// `feat/device-tools` branch answers with `device_tool_call`
/// frames over the session socket. This probe registers one
/// harmless tool while the probe page is open and watches for a
/// call. A received call proves presence; silence proves nothing
/// (an expert must actually invoke the tool), and the page says so.
/// Probe calls are never executed — they are refused with an error
/// result, and no system permission is ever requested.
enum DeviceProbeLogic {
    static let probeToolName = "clipboard.read"

    struct Call: Equatable {
        var callId: String
        var name: String
    }

    enum Presence: Equatable {
        /// Probe not registered yet / socket down.
        case notProbing
        /// Registered, no call received yet — inconclusive.
        case awaitingCall
        /// A device_tool_call arrived: server presence confirmed.
        case confirmed
    }

    nonisolated static func presence(
        registered: Bool, callReceived: Bool
    ) -> Presence {
        if callReceived { return .confirmed }
        return registered ? .awaitingCall : .notProbing
    }

    /// Parse a raw session-socket frame; nil unless it is a
    /// well-formed `device_tool_call` with id + name.
    nonisolated static func parseCall(from data: Data) -> Call? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              dict["type"] as? String == "device_tool_call",
              let callId = dict["call_id"] as? String, !callId.isEmpty,
              let name = dict["name"] as? String, !name.isEmpty else {
            return nil
        }
        return Call(callId: callId, name: name)
    }

    /// `device_tools.register` payload: one confirmation-gated
    /// probe tool, or an empty list to unregister on page exit.
    nonisolated static func registerPayload(probing: Bool) -> [String: Any] {
        guard probing else {
            return ["type": "device_tools.register", "tools": [[String: Any]]()]
        }
        return [
            "type": "device_tools.register",
            "tools": [[
                "name": probeToolName,
                "description":
                    "Probe only: reads the phone clipboard. "
                    + "Registered by the Octop client capability check; "
                    + "calls are refused, never executed.",
                "input_schema": ["type": "object", "properties": [String: Any]()],
                "requires_confirmation": true,
            ]],
        ]
    }

    /// Safe refusal for any probe call — the tool never runs.
    nonisolated static func refusalPayload(callId: String) -> [String: Any] {
        [
            "type": "device_tool_result",
            "call_id": callId,
            "error": "probe only: device tools are not enabled in this client yet",
        ]
    }
}
