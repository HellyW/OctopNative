import Foundation
import SwiftUI
import UserNotifications

/// Session socket: `WS /api/notifications/ws?token=…` — one per app
/// while signed in. Pushes `dashboard_push` (cron reminders, proactive
/// care, finished replies nobody was subscribed to). Same heartbeat /
/// reconnect discipline as the chat socket. Device-tool frames that
/// share this socket on newer servers decode to `.unknown` and are
/// ignored in this version.
@MainActor
final class SessionSocket: ObservableObject {
    var onDashboardPush: (@MainActor (String?, String?, String, String?) -> Void)?
    /// Fired when a device_tool_call proves server presence.
    var onDevicePresence: (@MainActor () -> Void)?

    @Published private(set) var isConnected = false
    /// Connect-apps probe state (see DeviceProbeLogic). The probe
    /// registers only while its page is open — never resident.
    @Published private(set) var probeRegistered = false
    @Published private(set) var presenceCallReceived = false
    @Published private(set) var lastProbeCallName: String?
    @Published private(set) var lastProbeCallAt: Date?
    private var probeActive = false

    private let baseURL: URL
    private let tokenProvider: @MainActor () -> String

    private var task: URLSessionWebSocketTask?
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var intentionalClose = false
    private var reconnectAttempt = 0
    /// Half-open watchdog clock, refreshed by the receive loop.
    private var lastInboundAt = Date()

    init(baseURL: URL, tokenProvider: @escaping @MainActor () -> String) {
        self.baseURL = baseURL
        self.tokenProvider = tokenProvider
    }

    func connect() {
        intentionalClose = false
        guard task == nil else { return }
        openSocket()
    }

    func disconnect() {
        intentionalClose = true
        isConnected = false
        probeRegistered = false
        pingTask?.cancel()
        pingTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }

    private func socketURL() -> URL? {
        WebSocketURL.make(
            baseURL: baseURL,
            path: "/api/notifications/ws",
            token: tokenProvider()
        )
    }

    private func openSocket() {
        guard let url = socketURL() else { return }
        let socket = URLSession.shared.webSocketTask(with: url)
        task = socket
        socket.resume()
        lastInboundAt = Date()
        startPing()
        receiveLoop(on: socket)
    }

    private func startPing() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: SocketReconnectPolicy.heartbeatNanoseconds)
                guard let self, !Task.isCancelled else { return }
                self.sendPing()
                // Half-open watchdog (see SocketReconnectPolicy):
                // writes into a dead peer's kernel buffer succeed,
                // so silence is the only signal — tear down and
                // reconnect.
                if SocketReconnectPolicy.isSilent(
                    since: self.lastInboundAt, now: Date()) {
                    self.teardownBroken()
                }
            }
        }
    }

    /// One send path for every outbound frame. An asynchronous send
    /// failure (dead socket that has not surfaced a receive error)
    /// tears the socket down and reconnects instead of dropping the
    /// frame silently; a stale socket's late callback is ignored by
    /// the identity guard.
    private func send(_ object: [String: Any]) {
        guard let task,
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        task.send(.string(text)) { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in
                guard let self, self.task === task else { return }
                self.teardownBroken()
            }
        }
    }

    private func sendPing() {
        send(["type": "ping"])
    }

    private func sendJSON(_ object: [String: Any]) {
        send(object)
    }

    /// Open the probe: register the harmless confirmation-gated
    /// tool. Re-registers automatically after a reconnect while
    /// the probe page stays open.
    func startDeviceProbe() {
        probeActive = true
        sendJSON(DeviceProbeLogic.registerPayload(probing: true))
        probeRegistered = task != nil
    }

    /// Close the probe: unregister (empty list). Presence evidence
    /// already gathered is kept for the capability store.
    func stopDeviceProbe() {
        probeActive = false
        if probeRegistered {
            sendJSON(DeviceProbeLogic.registerPayload(probing: false))
        }
        probeRegistered = false
    }

    private func receiveLoop(on socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .success(let message):
                    self.lastInboundAt = Date()
                    self.reconnectAttempt = 0
                    self.isConnected = true
                    if self.probeActive, !self.probeRegistered {
                        self.startDeviceProbe()
                    }
                    let data: Data?
                    switch message {
                    case .string(let text):
                        data = text.data(using: .utf8)
                    case .data(let raw):
                        data = raw
                    @unknown default:
                        data = nil
                    }
                    if let data {
                        if let call = DeviceProbeLogic.parseCall(from: data) {
                            // Presence proven. Never execute a probe
                            // call — refuse it safely and record it.
                            self.presenceCallReceived = true
                            self.lastProbeCallName = call.name
                            self.lastProbeCallAt = Date()
                            self.sendJSON(
                                DeviceProbeLogic.refusalPayload(
                                    callId: call.callId))
                            self.onDevicePresence?()
                        } else if case .dashboardPush(
                            let agentId, let threadId, let text, let agentName
                        ) = ServerFrame.decode(from: data) {
                            self.onDashboardPush?(
                                agentId, threadId, text, agentName)
                        }
                    }
                    if self.task === socket {
                        self.receiveLoop(on: socket)
                    }
                case .failure:
                    if self.task === socket {
                        self.teardownBroken()
                    }
                }
            }
        }
    }

    /// One teardown for receive failure and watchdog trips.
    private func teardownBroken() {
        isConnected = false
        probeRegistered = false
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        pingTask?.cancel()
        pingTask = nil
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard !intentionalClose else { return }
        reconnectAttempt += 1
        let attempt = reconnectAttempt
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(
                nanoseconds: SocketReconnectPolicy.sleepNanoseconds(attempt: attempt)
            )
            guard let self, !Task.isCancelled, !self.intentionalClose else { return }
            self.openSocket()
        }
    }
}

/// Local notifications for `dashboard_push` while the app is in the
/// background. Foreground pushes only refresh the conversation list —
/// the user is already looking at the app.
enum LocalNotifier {
    static func requestAuthorization() {
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .badge, .sound]) { _, _ in }
    }

    static func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title.isEmpty ? "Octop" : title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
