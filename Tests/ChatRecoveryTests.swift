import XCTest
@testable import OctopNative

final class ChatRecoveryTests: XCTestCase {
    @MainActor
    private func makeModel() throws -> ChatViewModel {
        let agent = try JSONDecoder().decode(
            AgentSummary.self, from: Data(#"{"agent_id":"octo","name":"项目助理"}"#.utf8))
        return ChatViewModel(agent: agent, thread: ThreadSummary(threadId: "t1"))
    }

    @MainActor
    func testLateDeltasDoNotRestartAFinishedTurn() throws {
        let model = try makeModel()
        model.handle(.turnStarted(turnId: "one", threadId: "t1"))
        model.handle(.token(content: "完成", threadId: "t1"))
        model.handle(.done(hitlPaused: false, threadId: "t1"))
        XCTAssertTrue(model.isBusy)
        model.handle(.turnEnded(failed: false, hitlPaused: false, threadId: "t1"))
        let finished = model.messages
        model.handle(.token(content: "迟到的回复", threadId: "t1"))
        model.handle(.reasoning(content: "迟到的思考", threadId: "t1"))
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(model.messages, finished)
        model.handle(.turnStarted(turnId: "two", threadId: "t1"))
        model.handle(.token(content: "下一轮", threadId: "t1"))
        model.handle(.turnStatus(active: false, threadId: "t1"))
        XCTAssertEqual(model.messages.last?.text, "下一轮")
        XCTAssertFalse(model.isBusy)
    }

    @MainActor
    func testOtherThreadDoesNotCloseThisStreamAndReconnectCanResume() throws {
        let model = try makeModel()
        model.handle(.turnStatus(active: false, threadId: "elsewhere"))
        model.handle(.token(content: "旧版服务器", threadId: nil))
        XCTAssertTrue(model.isBusy)
        model.handle(.turnStatus(active: false, threadId: "t1"))
        model.handle(.token(content: "已过期", threadId: nil))
        XCTAssertFalse(model.isBusy)
        model.handle(.turnStatus(active: true, threadId: "t1"))
        model.handle(.token(content: "已恢复", threadId: "t1"))
        model.handle(.done(hitlPaused: false, threadId: nil))
        XCTAssertEqual(model.messages.last?.text, "已恢复")
    }

    func testEchoUsesAnExplicitClientIDBeforeText() {
        let pending = PendingUserEcho(localID: "local-1", text: "原始文本")
        XCTAssertTrue(pending.matches(content: "原始…", clientID: "local-1", serverID: "m1"))
        XCTAssertFalse(pending.matches(content: "原始文本", clientID: "another", serverID: nil))
        XCTAssertTrue(pending.matches(content: "  原始文本\n", clientID: nil, serverID: "m1"))
        XCTAssertFalse(pending.matches(content: "其他设备", clientID: nil, serverID: nil))
        XCTAssertFalse(pending.matches(content: "原始…", clientID: nil, serverID: "m1"))
    }

    @MainActor
    func testDuplicateServerMessageAndHistoryUseTheSameIdentity() throws {
        let model = try makeModel()
        let frame = ServerFrame.decode(from: Data(
            #"{"type":"user","message_id":"m1","thread_id":"t1","content":"同步","client_pending_id":"local-3"}"#.utf8))
        XCTAssertEqual(frame, .user(content: "同步", threadId: "t1", clientPendingId: "local-3", messageId: "m1"))
        model.handle(frame)
        model.handle(frame)
        XCTAssertEqual(model.messages.map(\.id), ["m1"])
    }

    func testWatchdogOnlyFiresAfterThreeMissedHeartbeats() {
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertFalse(SocketReconnectPolicy.isSilent(since: start, now: start.addingTimeInterval(74)))
        XCTAssertTrue(SocketReconnectPolicy.isSilent(since: start, now: start.addingTimeInterval(75)))
        XCTAssertFalse(SocketReconnectPolicy.isSilent(since: start.addingTimeInterval(70), now: start.addingTimeInterval(75)))
    }
}
