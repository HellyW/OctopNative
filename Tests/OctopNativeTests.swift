import UIKit
import XCTest
@testable import OctopNative

final class BaseURLNormalizationTests: XCTestCase {
    func testAddsHTTPSWhenSchemeMissing() {
        XCTAssertEqual(
            APIClient.normalizeBaseURL("example.com")?.absoluteString,
            "https://example.com"
        )
        XCTAssertEqual(
            APIClient.normalizeBaseURL("example.com:8080")?.absoluteString,
            "https://example.com:8080"
        )
    }

    func testKeepsHTTPAndSubPathPrefix() {
        XCTAssertEqual(
            APIClient.normalizeBaseURL("http://nas.local:8080/octop/")?.absoluteString,
            "http://nas.local:8080/octop"
        )
    }

    func testStripsTrailingSlashQueryAndFragment() {
        XCTAssertEqual(
            APIClient.normalizeBaseURL("https://Example.COM/prefix/?x=1#frag")?.absoluteString,
            "https://example.com/prefix"
        )
    }

    func testRejectsInvalidInput() {
        XCTAssertNil(APIClient.normalizeBaseURL(""))
        XCTAssertNil(APIClient.normalizeBaseURL("   "))
        XCTAssertNil(APIClient.normalizeBaseURL("not a url"))
        XCTAssertNil(APIClient.normalizeBaseURL("ftp://example.com"))
        XCTAssertNil(APIClient.normalizeBaseURL("https://"))
    }

    func testAgentPathEncodesBridgeColons() {
        XCTAssertEqual(
            APIClient.agentPath("bridge:conn1:main"),
            "/api/agents/bridge%3Aconn1%3Amain"
        )
    }
}

final class ServerFrameDecodingTests: XCTestCase {
    private func frame(_ json: String) -> ServerFrame {
        ServerFrame.decode(from: Data(json.utf8))
    }

    func testTokenAndReasoning() {
        XCTAssertEqual(
            frame(#"{"type":"token","content":"你好","thread_id":"t1"}"#),
            .token(content: "你好", threadId: "t1")
        )
        XCTAssertEqual(
            frame(#"{"type":"reasoning","content":"想想"}"#),
            .reasoning(content: "想想", threadId: nil)
        )
    }

    func testLifecycleAndStatus() {
        XCTAssertEqual(
            frame(#"{"type":"turn.started","turn_id":"u1","seq":1,"phase":"run","thread_id":"t1"}"#),
            .turnStarted(turnId: "u1", threadId: "t1")
        )
        XCTAssertEqual(
            frame(#"{"type":"turn.ended","turn_id":"u1","failed":false,"thread_id":"t1"}"#),
            .turnEnded(failed: false, hitlPaused: false, threadId: "t1")
        )
        XCTAssertEqual(
            frame(#"{"type":"turn_status","thread_id":"t1","active":true}"#),
            .turnStatus(active: true, threadId: "t1")
        )
        XCTAssertEqual(frame(#"{"type":"pong"}"#), .pong)
        XCTAssertEqual(
            frame(#"{"type":"done","hitl_paused":true,"thread_id":"t1"}"#),
            .done(hitlPaused: true, threadId: "t1")
        )
    }

    func testToolCallChunkAndHarnessToolResult() {
        XCTAssertEqual(
            frame(#"{"type":"tool_call_chunk","name":"search","args":"{\"q\":","index":0,"display_name":"搜索"}"#),
            .toolCallChunk(name: "search", args: "{\"q\":", index: 0, displayName: "搜索", threadId: nil)
        )
        let result = frame(
            #"{"type":"tool_result","node":"tools","messages":[{"type":"tool","content":"结果文本","name":"search","tool_call_id":"c1","status":"ok"}]}"#
        )
        XCTAssertEqual(result, .toolResult(name: "search", outputText: "结果文本", threadId: nil))
    }

    func testFlatToolResultAndErrorAndTitleAndAttachmentAndUser() {
        XCTAssertEqual(
            frame(#"{"type":"tool_result","name":"calc","id":"c2","output":"42"}"#),
            .toolResult(name: "calc", outputText: "42", threadId: nil)
        )
        XCTAssertEqual(
            frame(#"{"type":"error","message":"炸了","error_code":"BOOM","thread_id":"t1"}"#),
            .error(message: "炸了", code: "BOOM", threadId: "t1")
        )
        XCTAssertEqual(
            frame(#"{"type":"thread_title","thread_id":"t1","title":"新标题"}"#),
            .threadTitle(title: "新标题", threadId: "t1")
        )
        XCTAssertEqual(
            frame(#"{"type":"attachment","kind":"image","url":"/api/x","filename":"a.png","mime_type":"image/png"}"#),
            .attachment(kind: "image", url: "/api/x", filename: "a.png",
                        mimeType: "image/png", path: nil, threadId: nil)
        )
        XCTAssertEqual(
            frame(#"{"type":"user","content":"hi","thread_id":"t1"}"#),
            .user(content: "hi", threadId: "t1")
        )
    }

    func testHitlRequiredWithQuestions() {
        let json = """
        {"type":"hitl_required","thread_id":"t1","request":{
          "pending_id":"p1",
          "action_requests":[{"name":"ask_user_question","args":{"questions":[
            {"question":"选哪个？","header":"方案","multi_select":false,
             "options":[{"label":"A","description":"快"},{"label":"B"}]}
          ]}}],
          "review_configs":[{"action_name":"ask_user_question","allowed_decisions":["respond"]}]
        }}
        """
        guard case .hitlRequired(let request, let threadId) = frame(json) else {
            return XCTFail("expected hitlRequired")
        }
        XCTAssertEqual(threadId, "t1")
        XCTAssertEqual(request.pendingId, "p1")
        XCTAssertEqual(request.actionRequests.count, 1)
        let questions = request.actionRequests[0].questions
        XCTAssertEqual(questions.count, 1)
        XCTAssertEqual(questions[0].question, "选哪个？")
        XCTAssertEqual(questions[0].options.map { $0.label }, ["A", "B"])
        XCTAssertEqual(questions[0].options[0].description, "快")
    }

    func testUnknownFrameDegrades() {
        XCTAssertEqual(
            frame(#"{"type":"steer.ack","status":"queued"}"#),
            .unknown(type: "steer.ack")
        )
        XCTAssertEqual(
            frame(#"{"type":"brand_new_frame","payload":{"x":1}}"#),
            .unknown(type: "brand_new_frame")
        )
        XCTAssertEqual(frame("not json"), .unknown(type: ""))
        XCTAssertEqual(frame(#"{"no_type":true}"#), .unknown(type: ""))
    }
}

final class ErrorEnvelopeTests: XCTestCase {
    func testOctopEnvelope() {
        let data = Data(#"{"error":{"code":"AUTH_FAILED","message":"密码错误","details":{}}}"#.utf8)
        let error = APIError.parse(status: 401, data: data)
        XCTAssertEqual(error.code, "AUTH_FAILED")
        XCTAssertEqual(error.message, "密码错误")
        XCTAssertTrue(error.isUnauthorized)
    }

    func testUserDisabled() {
        let data = Data(#"{"error":{"code":"USER_DISABLED","message":"disabled"}}"#.utf8)
        let error = APIError.parse(status: 403, data: data)
        XCTAssertTrue(error.isUserDisabled)
    }

    func testBareFastAPIDetail() {
        let data = Data(#"{"detail":"Not Found"}"#.utf8)
        let error = APIError.parse(status: 404, data: data)
        XCTAssertEqual(error.message, "Not Found")
        XCTAssertTrue(error.isMissingEndpoint)
    }

    func testSetupRequiredBody() {
        let data = Data(#"{"setup_required":true}"#.utf8)
        let error = APIError.parse(status: 503, data: data)
        XCTAssertEqual(error.code, "SETUP_REQUIRED")
    }

    func testGarbageBody() {
        let error = APIError.parse(status: 500, data: Data("oops".utf8))
        XCTAssertEqual(error.code, "HTTP_500")
        XCTAssertEqual(error.displayMessage, "请求失败（500）")
    }
}

final class HistoryDecodingTests: XCTestCase {
    func testTolerantHistoryPage() throws {
        let json = """
        {
          "thread_id": "t1",
          "has_more": true,
          "limit": 50,
          "offset": 0,
          "turn_active": false,
          "hitl_pending": null,
          "some_future_field": {"nested": true},
          "messages": [
            {"id":"m1","role":"user","timestamp":1767000000000,
             "content":[{"type":"text","text":"问题"}],
             "inbound_attachments":[{"filename":"a.png","media_type":"image/png","kind":"image","workspace_path":"inbound/a.png"}]},
            {"id":"m2","role":"assistant","timestamp":1767000001,
             "content":[
               {"type":"thinking","thinking":"思考"},
               {"type":"tool_use","name":"search","id":"c1","input":{"q":"x"}},
               {"type":"text","text":"回答"},
               {"type":"future_block","whatever":1}
             ]},
            {"role":"tool","content":[
               {"type":"tool_result","id":"c1","name":"search","output":"工具结果"}
             ]},
            {"id":"m4","role":"assistant","content":"纯文本内容"}
          ]
        }
        """
        let page = try JSONDecoder().decode(HistoryPage.self, from: Data(json.utf8))
        XCTAssertEqual(page.threadId, "t1")
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.messages.count, 4)
        XCTAssertEqual(page.messages[0].readableText, "问题")
        XCTAssertEqual(page.messages[0].inboundAttachments.first?.filename, "a.png")
        // Millisecond and second timestamps both land in 2025-12.
        XCTAssertNotNil(page.messages[0].timestamp)
        XCTAssertNotNil(page.messages[1].timestamp)
        XCTAssertEqual(page.messages[3].readableText, "纯文本内容")

        let display = ChatViewModel.displayMessages(from: page.messages)
        // user + assistant (tool row folded in) + plain assistant
        XCTAssertEqual(display.count, 3)
        XCTAssertEqual(display[1].reasoning, "思考")
        XCTAssertEqual(display[1].text, "回答")
        XCTAssertEqual(display[1].tools.count, 1)
        XCTAssertEqual(display[1].tools[0].resultText, "工具结果")
    }

    func testHitlPendingBooleanDegradesToNil() throws {
        let json = """
        {"thread_id":"t1","messages":[],"has_more":false,
         "turn_active":true,"hitl_pending":true}
        """
        let page = try JSONDecoder().decode(HistoryPage.self, from: Data(json.utf8))
        XCTAssertNil(page.hitlPending)
        XCTAssertTrue(page.turnActive)
    }

    func testThreadEpochZeroAndISO() throws {
        let json = """
        [
          {"thread_id":"a","title":"  标题  ","last_active":0,"created_at":1767000000,
           "pinned":true,"unread_count":2,"turn_active":false},
          {"thread_id":"b","last_active":"2026-12-29T12:00:00Z","pinned":false}
        ]
        """
        let threads = try JSONDecoder().decode([ThreadSummary].self, from: Data(json.utf8))
        XCTAssertNil(threads[0].lastActive)
        XCTAssertNotNil(threads[0].createdAt)
        XCTAssertEqual(threads[0].displayTitle, "标题")
        XCTAssertNotNil(threads[1].lastActive)
        XCTAssertEqual(threads[1].displayTitle, "新对话")
    }

    func testAgentAndLoginDecoding() throws {
        let agentJSON = """
        {"id":7,"agent_id":"main","name":"主专家","kind":"expert","state":"running",
         "unread_count":3,"is_shared":false,"member_ids":[],"future":1}
        """
        let agent = try JSONDecoder().decode(AgentSummary.self, from: Data(agentJSON.utf8))
        XCTAssertEqual(agent.rowID, "7")
        XCTAssertEqual(agent.agentId, "main")
        XCTAssertEqual(agent.unreadCount, 3)

        let loginJSON = """
        {"mfa_required":true,"mfa_token":"tok","methods":["totp","recovery"],"user_hint":"a***"}
        """
        let login = try JSONDecoder().decode(LoginResponse.self, from: Data(loginJSON.utf8))
        XCTAssertTrue(login.mfaRequired)
        XCTAssertEqual(login.methods, ["totp", "recovery"])
        XCTAssertNil(login.accessToken)
    }
}

final class MarkdownSegmentTests: XCTestCase {
    func testCodeFenceSplit() {
        let segments = MarkdownText.segments(of: "前言\n```swift\nlet a = 1\n```\n结尾")
        XCTAssertEqual(segments.count, 3)
        XCTAssertEqual(segments[1], .code("let a = 1"))
    }

    func testPlainText() {
        XCTAssertEqual(MarkdownText.segments(of: "你好 **世界**"), [.markdown("你好 **世界**")])
    }
}

final class ExtraModelDecodingTests: XCTestCase {
    func testResolvedModelRef() throws {
        let json = """
        [{"provider_name":"prov","model":"m-1","name":"Model One","reasoning":true},
         {"provider_name":"prov2","model":"m-2"}]
        """
        let models = try JSONDecoder().decode([ResolvedModel].self, from: Data(json.utf8))
        XCTAssertEqual(models.count, 2)
        XCTAssertEqual(models[0].ref, "prov/m-1")
        XCTAssertEqual(models[0].displayName, "Model One")
        XCTAssertEqual(models[1].displayName, "m-2")
    }

    func testUploadResultAndTurnAttachment() throws {
        let json = """
        {"workspace_path":"inbound/a.png","url":"/api/agents/main/media/preview?source=inbound%2Fa.png",
         "filename":"a.png","media_type":"image/png"}
        """
        let upload = try JSONDecoder().decode(UploadResult.self, from: Data(json.utf8))
        let attachment = TurnAttachment(upload: upload)
        XCTAssertTrue(attachment.isImage)
        XCTAssertEqual(attachment.kind, "image")
        XCTAssertEqual(attachment.workspacePath, "inbound/a.png")
    }

    func testUsageSummary() throws {
        let json = """
        {"window":"last_30d","granularity":"by_day","range_start":1,"range_end":2,
         "input_tokens":100,"uncached_input_tokens":60,"cache_read_tokens":40,
         "cache_write_tokens":0,"output_tokens":50,"reasoning_tokens":10,
         "total_tokens":160,"model_calls":3,"turns":2,"cache_hit_percent":40,
         "avg_per_turn":80.0,
         "buckets":[{"key":"2026-12-29","label":"2026-12-29","input_tokens":100,
           "output_tokens":50,"total_tokens":160,"turns":2}]}
        """
        let summary = try JSONDecoder().decode(UsageSummary.self, from: Data(json.utf8))
        XCTAssertEqual(summary.totalTokens, 160)
        XCTAssertEqual(summary.cacheHitPercent, 40)
        XCTAssertEqual(summary.buckets.first?.displayLabel, "2026-12-29")
    }

    func testKnowledgeBaseAndDocument() throws {
        let baseJSON = """
        {"knowledge_base_id":"kb1","name":"资料","description":null,"shared":true,
         "owner_user_id":7,"owner_username":"someone","doc_count":3,"default_open":true}
        """
        let base = try JSONDecoder().decode(KnowledgeBase.self, from: Data(baseJSON.utf8))
        XCTAssertEqual(base.id, "kb1")
        XCTAssertEqual(base.ownerUserId, "7")
        XCTAssertTrue(base.defaultOpen)

        let docJSON = """
        [{"id":"d1","document_id":"d1","path":"notes/a.md","filename":"a.md",
          "is_dir":false,"byte_size":2048,"status":"processing","chunk_count":0},
         {"path":"notes","filename":"notes","is_dir":true}]
        """
        let docs = try JSONDecoder().decode(
            [KnowledgeDocument].self, from: Data(docJSON.utf8)
        )
        XCTAssertTrue(docs[0].isIndexing)
        XCTAssertEqual(docs[0].statusText, "索引中")
        XCTAssertTrue(docs[1].isDir)
        XCTAssertEqual(docs[1].id, "notes")
    }

    func testKnowledgeCapability() throws {
        let json = """
        {"feature_enabled":true,"usable":true,
         "limits":{"max_bases_per_owner":5,"max_docs_per_kb":100,
                   "max_document_bytes":10485760}}
        """
        let capability = try JSONDecoder().decode(
            KnowledgeCapability.self, from: Data(json.utf8)
        )
        XCTAssertTrue(capability.usable)
        XCTAssertEqual(capability.maxDocumentBytes, 10485760)
    }

    func testCronJobTriggerText() throws {
        let json = """
        [{"id":"c1","name":"晨报","trigger":"cron:0 9 * * *","prompt":"汇报",
          "enabled":true,"task_type":"agent","last_run_at":1767000000,
          "last_status":"ok"},
         {"id":"c2","name":null,"trigger":"interval:3600","prompt":"喝水",
          "enabled":false,"task_type":"text"}]
        """
        let jobs = try JSONDecoder().decode([CronJob].self, from: Data(json.utf8))
        XCTAssertEqual(jobs[0].displayName, "晨报")
        XCTAssertEqual(jobs[0].triggerText, "Cron 0 9 * * *")
        XCTAssertNotNil(jobs[0].lastRunAt)
        XCTAssertEqual(jobs[1].displayName, "喝水")
        XCTAssertEqual(jobs[1].triggerText, "每 1 小时")
    }

    func testVoiceModels() throws {
        let active = try JSONDecoder().decode(
            ActiveVoice.self,
            from: Data(#"{"stt":"browser","tts":"browser","stt_realtime":false}"#.utf8)
        )
        XCTAssertEqual(active.stt, "browser")
        let providers = try JSONDecoder().decode(
            [VoiceProvider].self,
            from: Data(#"[{"id":3,"name":"cloud-stt","kind":"tencent","capability":"stt","enabled":true}]"#.utf8)
        )
        XCTAssertEqual(providers[0].id, "3")
        XCTAssertTrue(providers[0].supports("stt"))
        XCTAssertFalse(providers[0].supports("tts"))
    }

    func testPreferencesAndAgentStatus() throws {
        let preferences = try JSONDecoder().decode(
            Preferences.self,
            from: Data(#"{"locale":"zh","preferred_model":null,"timezone":"Asia/Shanghai"}"#.utf8)
        )
        XCTAssertEqual(preferences.locale, "zh")

        let status = try JSONDecoder().decode(
            AgentStatus.self,
            from: Data(#"{"state":"running","last_error":null,"channels":[{"id":"1","kind":"web","name":"网页"}],"cron_jobs":[{"id":"c1"}]}"#.utf8)
        )
        XCTAssertEqual(status.stateText, "运行中")
        XCTAssertEqual(status.channelNames, ["网页"])
        XCTAssertEqual(status.cronJobCount, 1)
    }

    func testToolSettingsShapes() {
        let arrayShape = ToolSettings.decode(
            from: Data(#"{"tools":[{"name":"search","enabled":true},{"name":"shell","enabled":false}]}"#.utf8)
        )
        XCTAssertEqual(arrayShape.toggles.count, 2)
        XCTAssertEqual(arrayShape.toggles[1].enabled, false)
        XCTAssertNotNil(arrayShape.encodedBody())

        let mapShape = ToolSettings.decode(
            from: Data(#"{"search":true,"shell":false,"other":"x"}"#.utf8)
        )
        XCTAssertEqual(mapShape.toggles.map { $0.name }, ["search", "shell"])

        let nested = ToolSettings.decode(
            from: Data(#"{"settings":{"search":false}}"#.utf8)
        )
        XCTAssertEqual(nested.toggles.first?.enabled, false)

        let garbage = ToolSettings.decode(from: Data("nope".utf8))
        XCTAssertTrue(garbage.toggles.isEmpty)
    }

    func testDashboardPushFrame() {
        let frame = ServerFrame.decode(
            from: Data(#"{"type":"dashboard_push","agent_id":"main","thread_id":"t1","text":"提醒内容","agent_name":"主专家"}"#.utf8)
        )
        XCTAssertEqual(
            frame,
            .dashboardPush(
                agentId: "main", threadId: "t1",
                text: "提醒内容", agentName: "主专家"
            )
        )
    }

    func testThreadReasoningFields() throws {
        let json = """
        {"thread_id":"t1","pinned":false,"conversation_mode":"plan",
         "reasoning_mode":"enabled","reasoning_effort":"high",
         "model_ref":"prov/m-1"}
        """
        let thread = try JSONDecoder().decode(ThreadSummary.self, from: Data(json.utf8))
        XCTAssertEqual(thread.conversationMode, "plan")
        XCTAssertEqual(thread.reasoningMode, "enabled")
        XCTAssertEqual(thread.modelRef, "prov/m-1")
    }
}

final class VoiceCallTests: XCTestCase {
    func testVoiceFallback() {
        XCTAssertEqual(CallVoices.all.count, 12)
        XCTAssertEqual(CallVoices.knownID("longanqian_v3.1"), "longanqian_v3.1")
        XCTAssertEqual(CallVoices.knownID("no-such-voice"), CallVoices.defaultID)
        XCTAssertEqual(CallVoices.knownID(nil), CallVoices.defaultID)
    }

    func testKeyCleaningAndHint() {
        XCTAssertEqual(CallSettings.cleanKey("  abc123  "), "abc123")
        XCTAssertNil(CallSettings.cleanKey(""))
        XCTAssertNil(CallSettings.cleanKey("has space"))
        XCTAssertNil(CallSettings.cleanKey(String(repeating: "a", count: 300)))
        XCTAssertEqual(CallSettings.keyHint("12345678ab12"), "****ab12")
        XCTAssertEqual(CallSettings.keyHint("short"), "****")
    }

    func testEndpointCleaning() {
        XCTAssertEqual(CallSettings.cleanURL(""), CallSettings.defaultURL)
        XCTAssertEqual(
            CallSettings.cleanURL("wss://example.com/realtime/?x=1"),
            "wss://example.com/realtime")
        XCTAssertNil(CallSettings.cleanURL("https://example.com"))
        XCTAssertEqual(CallSettings.cleanModel(""), CallSettings.defaultModel)
        XCTAssertEqual(CallSettings.cleanModel("qwen-audio-3.1"), "qwen-audio-3.1")
        XCTAssertNil(CallSettings.cleanModel("bad model!"))
        let endpoint = CallEndpoint()
        XCTAssertTrue(endpoint.isDefault)
        XCTAssertEqual(
            endpoint.socketURL()?.absoluteString,
            CallSettings.defaultURL + "?model=" + CallSettings.defaultModel)
    }

    func testPrefsTolerantParse() {
        XCTAssertEqual(CallPrefs.parse(nil), CallPrefs())
        XCTAssertEqual(CallPrefs.parse(Data("nope".utf8)), CallPrefs())
        let parsed = CallPrefs.parse(Data(
            #"{"voice":"gone","greeting":false,"agentVoices":{"a1":"libai_v3.1","a2":"gone"},"costMode":"saver","sensitivity":"high"}"#.utf8))
        XCTAssertEqual(parsed.voice, CallVoices.defaultID)
        XCTAssertFalse(parsed.greeting)
        XCTAssertTrue(parsed.speaker)
        XCTAssertEqual(parsed.agentVoices, ["a1": "libai_v3.1"])
        XCTAssertEqual(parsed.voice(for: "a1"), "libai_v3.1")
        XCTAssertEqual(parsed.voice(for: "other"), CallVoices.defaultID)
        XCTAssertEqual(parsed.costMode, .saver)
        XCTAssertEqual(parsed.sensitivity, .high)
        XCTAssertEqual(parsed.sensitivity.vadThreshold, 0.55)
    }

    func testInstructionsBuild() {
        let recent = (0..<15).map {
            CallLine(isUser: $0 % 2 == 0, text: "第\($0)句")
        }
        let text = CallPrompts.buildInstructions(
            name: "杜晓若",
            now: Date(timeIntervalSince1970: 0),
            timezone: TimeZone(identifier: "Asia/Shanghai")!,
            persona: ["SOUL.md": "说话简短。"],
            recent: recent,
            tasksEnabled: true,
            greeting: true)
        XCTAssertTrue(text.contains("你是「杜晓若」"))
        XCTAssertTrue(text.contains("说话简短。"))
        XCTAssertTrue(text.contains("run_bot_task"))
        XCTAssertTrue(text.contains("打个招呼"))
        // Only the last 12 lines survive.
        XCTAssertFalse(text.contains("第2句"))
        XCTAssertTrue(text.contains("第14句"))

        let noTasks = CallPrompts.buildInstructions(
            name: "Ops", now: Date(), timezone: .current,
            persona: [:], recent: [], tasksEnabled: false, greeting: false)
        XCTAssertTrue(noTasks.contains("不能操作文件"))
        XCTAssertFalse(noTasks.contains("run_bot_task"))
    }

    func testNotesAndShortResult() {
        XCTAssertTrue(CallPrompts.noteText(.confirm(summary: "发邮件"))
            .contains("confirm_bot_task"))
        XCTAssertTrue(CallPrompts.noteText(.done(result: "好了"))
            .contains("完整内容已经发在聊天里"))
        XCTAssertTrue(CallPrompts.noteText(.approvedOnScreen)
            .contains("屏幕上同意"))
        let long = String(repeating: "字", count: 2000)
        XCTAssertEqual(CallPrompts.shortResult(long).count, 1200)
        XCTAssertEqual(CallPrompts.shortResult("a  b\n c"), "a b c")
        XCTAssertEqual(CallPrompts.taskTitle("查一下  明天的天气"), "查一下 明天的天气")
    }

    func testTaskArguments() {
        XCTAssertEqual(
            CallPrompts.taskArguments(#"{"task":"查天气"}"#)["task"] as? String,
            "查天气")
        XCTAssertEqual(
            CallPrompts.taskArguments(["approve": true])["approve"] as? Bool,
            true)
        XCTAssertTrue(CallPrompts.taskArguments("not json").isEmpty)
        XCTAssertTrue(CallPrompts.taskArguments(nil).isEmpty)
        XCTAssertTrue(CallPrompts.taskArguments("[1,2]").isEmpty)
        let specs = CallPrompts.taskToolSpecs()
        XCTAssertEqual(specs.count, 3)
    }

    func testErrorMapping() {
        XCTAssertEqual(CallErrorCode.fromHandshakeStatus(401), .keyInvalid)
        XCTAssertEqual(CallErrorCode.fromHandshakeStatus(403), .keyInvalid)
        XCTAssertEqual(CallErrorCode.fromHandshakeStatus(402), .keyNoBalance)
        XCTAssertEqual(CallErrorCode.fromHandshakeStatus(429), .busy)
        XCTAssertEqual(CallErrorCode.fromHandshakeStatus(503), .unavailable)
        XCTAssertEqual(CallErrorCode.fromHandshakeStatus(500), .network)
        XCTAssertEqual(
            CallErrorCode.fromEventError(["code": "InvalidApiKey"]),
            .keyInvalid)
        XCTAssertEqual(
            CallErrorCode.fromEventError(["code": "Arrearage"]),
            .keyNoBalance)
        XCTAssertEqual(
            CallErrorCode.fromEventError(["code": "whatever"]),
            .unavailable)
        XCTAssertTrue(CallErrorCode.isIdleClose(
            ["code": "response_idle_timeout"]))
        XCTAssertFalse(CallErrorCode.isIdleClose(["code": "other"]))
        XCTAssertTrue(CallErrorCode.keyRequired.isKeyProblem)
        XCTAssertFalse(CallErrorCode.network.isKeyProblem)
    }

    func testSessionConfig() {
        let quality = RealtimeClient.sessionConfig(
            instructions: "hi", voice: "longanqian_v3.1",
            vadThreshold: 0.7, textOnly: false, tasksEnabled: true)
        XCTAssertEqual(quality["modalities"] as? [String], ["text", "audio"])
        XCTAssertEqual(quality["max_history_turns"] as? Int, 20)
        XCTAssertNotNil(quality["tools"])
        let saver = RealtimeClient.sessionConfig(
            instructions: "hi", voice: "longanqian_v3.1",
            vadThreshold: 0.55, textOnly: true, tasksEnabled: false)
        XCTAssertEqual(saver["modalities"] as? [String], ["text"])
        XCTAssertEqual(saver["max_history_turns"] as? Int, 8)
        XCTAssertNil(saver["tools"])
    }

    func testMicGate() {
        var gate = MicGate(sensitivity: .medium)
        let silence = [Int16](repeating: 0, count: CallPCM.frameSamples)
        let loud = [Int16](repeating: 16000, count: CallPCM.frameSamples)
        for _ in 0..<6 {
            XCTAssertTrue(gate.push(silence).allSatisfy { $0 == 0 })
        }
        var heardLoud = false
        for _ in 0..<8 {
            if gate.push(loud).contains(where: { $0 != 0 }) {
                heardLoud = true
            }
        }
        XCTAssertTrue(heardLoud)
    }
}

final class CommonSupportTests: XCTestCase {
    func testReconnectBackoffCurve() {
        XCTAssertEqual(SocketReconnectPolicy.delaySeconds(attempt: 1), 1)
        XCTAssertEqual(SocketReconnectPolicy.delaySeconds(attempt: 2), 2)
        XCTAssertEqual(SocketReconnectPolicy.delaySeconds(attempt: 5), 16)
        XCTAssertEqual(SocketReconnectPolicy.delaySeconds(attempt: 6), 30)
        XCTAssertEqual(SocketReconnectPolicy.delaySeconds(attempt: 20), 30)
    }

    func testChatTimeFormatterBuckets() {
        let calendar = Calendar.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 14, minute: 5))!
        let today = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 9, minute: 30))!
        let yesterday = calendar.date(from: DateComponents(year: 2026, month: 6, day: 14, hour: 23, minute: 0))!
        let thisYear = calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 8, minute: 0))!
        let older = calendar.date(from: DateComponents(year: 2025, month: 12, day: 31, hour: 8, minute: 0))!
        XCTAssertEqual(ChatTimeFormatter.string(from: today, now: now), "09:30")
        XCTAssertEqual(ChatTimeFormatter.string(from: yesterday, now: now), "昨天")
        XCTAssertEqual(ChatTimeFormatter.string(from: thisYear, now: now), "1月2日")
        XCTAssertEqual(ChatTimeFormatter.string(from: older, now: now), "2025/12/31")
    }

    func testJSONDictionaryAccessors() {
        let dict: [String: Any] = ["name": "x", "flag": true, "nested": ["a": 1]]
        XCTAssertEqual(dict.jsonString("name"), "x")
        XCTAssertNil(dict.jsonString("missing"))
        XCTAssertEqual(dict.jsonBool("flag"), true)
        XCTAssertNotNil(dict.jsonDict("nested"))
    }
}

// MARK: - Chat experience overhaul (2026-12-30)

final class ChatStateDerivationTests: XCTestCase {
    func testTurnStatePriority() {
        XCTAssertEqual(
            ChatTurnState.derive(isBusy: false, hasPendingHitl: false,
                                 isCancelling: false, turnHadError: false,
                                 hasStreamedContent: false),
            .idle)
        XCTAssertEqual(
            ChatTurnState.derive(isBusy: true, hasPendingHitl: false,
                                 isCancelling: false, turnHadError: false,
                                 hasStreamedContent: false),
            .starting)
        XCTAssertEqual(
            ChatTurnState.derive(isBusy: true, hasPendingHitl: false,
                                 isCancelling: false, turnHadError: false,
                                 hasStreamedContent: true),
            .running)
        XCTAssertEqual(
            ChatTurnState.derive(isBusy: true, hasPendingHitl: true,
                                 isCancelling: true, turnHadError: false,
                                 hasStreamedContent: true),
            .waitingApproval)
        XCTAssertEqual(
            ChatTurnState.derive(isBusy: true, hasPendingHitl: false,
                                 isCancelling: true, turnHadError: false,
                                 hasStreamedContent: true),
            .cancelling)
        XCTAssertEqual(
            ChatTurnState.derive(isBusy: false, hasPendingHitl: false,
                                 isCancelling: false, turnHadError: true,
                                 hasStreamedContent: false),
            .failed)
    }

    func testDraftKeyIsPerAgentAndThread() {
        XCTAssertEqual(
            DraftStore.key(agentId: "a1", threadId: "t1"), "draft.a1.t1")
        XCTAssertNotEqual(
            DraftStore.key(agentId: "a1", threadId: "t1"),
            DraftStore.key(agentId: "a1", threadId: "t2"))
        XCTAssertNotEqual(
            DraftStore.key(agentId: "a1", threadId: "t1"),
            DraftStore.key(agentId: "a2", threadId: "t1"))
    }

    func testScrollPolicy() {
        XCTAssertTrue(ChatScrollPolicy.shouldFollow(
            isNearBottom: true, lastMessageIsOwn: false,
            prependedHistory: false))
        XCTAssertFalse(ChatScrollPolicy.shouldFollow(
            isNearBottom: false, lastMessageIsOwn: false,
            prependedHistory: false))
        XCTAssertTrue(ChatScrollPolicy.shouldFollow(
            isNearBottom: false, lastMessageIsOwn: true,
            prependedHistory: false))
        XCTAssertFalse(ChatScrollPolicy.shouldFollow(
            isNearBottom: true, lastMessageIsOwn: true,
            prependedHistory: true))
    }

    func testToolArgsFormatting() {
        XCTAssertTrue(ToolArgsFormatter.isCompleteJSON("{\"a\":1}"))
        XCTAssertFalse(ToolArgsFormatter.isCompleteJSON("{\"a\":"))
        XCTAssertFalse(ToolArgsFormatter.isCompleteJSON(""))
        XCTAssertEqual(
            ToolArgsFormatter.displayText("{\"b\":2,\"a\":1}"),
            "{\n  \"a\" : 1,\n  \"b\" : 2\n}")
        XCTAssertEqual(
            ToolArgsFormatter.displayText("{\"a\":"),
            "{\"a\":")
    }
}

final class HistoryMergeTests: XCTestCase {
    private func message(
        _ id: String, role: String, text: String,
        queued: Bool = false, failed: Bool = false,
        streaming: Bool = false,
        state: MessageSendState = .sent
    ) -> DisplayMessage {
        DisplayMessage(
            id: id, role: role, text: text, reasoning: "", tools: [],
            attachments: [], isStreaming: streaming, errorText: nil,
            sendFailed: failed, isQueued: queued, sendState: state)
    }

    func testKeepsQueuedAndFailedLocals() {
        let history = [message("h1", role: "user", text: "你好"),
                       message("h2", role: "assistant", text: "您好")]
        let local = history + [
            message("local-1", role: "user", text: "下一条",
                    queued: true, state: .queued),
            message("local-2", role: "user", text: "失败的",
                    failed: true, state: .failed),
        ]
        let merged = ChatViewModel.mergeNewest(
            history: history, local: local, keepStreaming: false)
        XCTAssertEqual(merged.map(\.id), ["h1", "h2", "local-1", "local-2"])
    }

    func testDropsSentLocalAlreadyInHistoryByTextOnce() {
        let history = [message("h1", role: "user", text: "好"),
                       message("h2", role: "assistant", text: "嗯")]
        let local = [
            message("local-1", role: "user", text: "好", state: .sent),
            message("local-2", role: "user", text: "好", state: .sending),
        ]
        let merged = ChatViewModel.mergeNewest(
            history: history, local: local, keepStreaming: false)
        // One history match consumed once; the identical second
        // send is not over-merged away.
        XCTAssertEqual(merged.map(\.id), ["h1", "h2", "local-2"])
    }

    func testStreamingBubbleKeptOnlyWhileTurnActive() {
        let history = [message("h1", role: "user", text: "问")]
        let local = history + [
            message("stream-1", role: "assistant", text: "答一半",
                    streaming: true),
        ]
        XCTAssertEqual(
            ChatViewModel.mergeNewest(
                history: history, local: local, keepStreaming: true
            ).map(\.id),
            ["h1", "stream-1"])
        XCTAssertEqual(
            ChatViewModel.mergeNewest(
                history: history, local: local, keepStreaming: false
            ).map(\.id),
            ["h1"])
    }
}

final class MarkdownBlockTests: XCTestCase {
    func testHeadingListQuoteRule() {
        let blocks = MarkdownText.blocks(
            of: "# 标题\n\n- 一\n- 二\n\n> 引用\n\n---\n\n正文")
        XCTAssertEqual(blocks, [
            .heading(level: 1, text: "标题"),
            .list(items: [.init(text: "一"), .init(text: "二")], ordered: false),
            .quote("引用"),
            .rule,
            .paragraph("正文"),
        ])
    }

    func testOrderedListAndTable() {
        let blocks = MarkdownText.blocks(
            of: "1. 甲\n2. 乙\n\n| 列A | 列B |\n| --- | --- |\n| 1 | 2 |")
        XCTAssertEqual(blocks, [
            .list(items: [.init(text: "甲"), .init(text: "乙")], ordered: true),
            .table(header: ["列A", "列B"], rows: [["1", "2"]], alignments: [.trailing, .trailing]),
        ])
    }

    func testCodeLanguageAndUnclosedFence() {
        XCTAssertEqual(
            MarkdownText.blocks(of: "```swift\nlet a = 1\n```"),
            [.code(language: "swift", code: "let a = 1")])
        XCTAssertEqual(
            MarkdownText.blocks(of: "```\npartial"),
            [.code(language: nil, code: "partial")])
    }

    func testNestedTaskListAndImage() {
        let blocks = MarkdownText.blocks(
            of: "- [x] 完成\n  - 子项\n- [ ] 待办\n\n![图注](https://example.com/a.png)")
        XCTAssertEqual(blocks, [
            .list(items: [
                .init(text: "完成", level: 0, checked: true),
                .init(text: "子项", level: 1),
                .init(text: "待办", level: 0, checked: false),
            ], ordered: false),
            .image(alt: "图注", url: "https://example.com/a.png"),
        ])
    }

    func testTableDeclaredAlignments() {
        let blocks = MarkdownText.blocks(
            of: "| 左 | 中 | 右 |\n| :--- | :---: | ---: |\n| a | b | c |")
        XCTAssertEqual(blocks, [
            .table(
                header: ["左", "中", "右"], rows: [["a", "b", "c"]],
                alignments: [.leading, .center, .trailing]),
        ])
    }

    func testNumericCellAndColumnWidths() {
        XCTAssertTrue(MarkdownText.isNumericCell("1,234.5"))
        XCTAssertTrue(MarkdownText.isNumericCell("98%"))
        XCTAssertFalse(MarkdownText.isNumericCell("说明文字"))
        let widths = MarkdownText.columnWidths(
            header: ["名", "值"], rows: [["短", "123456789012345678901234567890"]])
        XCTAssertEqual(widths.count, 2)
        XCTAssertGreaterThanOrEqual(widths[0], 72)
        XCTAssertLessThanOrEqual(widths[1], 220)
    }

    func testPartialTableStaysParagraph() {
        let blocks = MarkdownText.blocks(of: "| 列A | 列B |")
        XCTAssertEqual(blocks, [.paragraph("| 列A | 列B |")])
    }
}

// MARK: - Cancel escalation / watchdog / queue gate (2026-12-30)

final class CancelEscalationTests: XCTestCase {
    func testLadderStepsInOrder() {
        func step(_ elapsed: TimeInterval, resub: Bool = false,
                  retried: Bool = false) -> CancelEscalation.Step? {
            CancelEscalation.dueStep(
                elapsed: elapsed, isBusy: true, isCancelling: true,
                resubscribed: resub, retried: retried)
        }
        XCTAssertNil(step(0))
        XCTAssertNil(step(2.9))
        XCTAssertEqual(step(3), .resubscribe)
        XCTAssertNil(step(5, resub: true))
        XCTAssertEqual(step(8, resub: true), .retryCancel)
        XCTAssertNil(step(12, resub: true, retried: true))
        XCTAssertEqual(step(15, resub: true, retried: true), .giveUp)
        XCTAssertEqual(step(60, resub: true, retried: true), .giveUp)
    }

    func testLadderStopsWhenConfirmedOrNotCancelling() {
        XCTAssertNil(CancelEscalation.dueStep(
            elapsed: 30, isBusy: false, isCancelling: true,
            resubscribed: false, retried: false))
        XCTAssertNil(CancelEscalation.dueStep(
            elapsed: 30, isBusy: true, isCancelling: false,
            resubscribed: false, retried: false))
    }

    func testWatchdogThreshold() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(TurnWatchdog.isStalled(
            isBusy: true, hasPendingHitl: false, lastFrameAt: start,
            now: start.addingTimeInterval(119)))
        XCTAssertTrue(TurnWatchdog.isStalled(
            isBusy: true, hasPendingHitl: false, lastFrameAt: start,
            now: start.addingTimeInterval(120)))
        XCTAssertFalse(TurnWatchdog.isStalled(
            isBusy: false, hasPendingHitl: false, lastFrameAt: start,
            now: start.addingTimeInterval(600)))
        // Waiting on the user is not a stall.
        XCTAssertFalse(TurnWatchdog.isStalled(
            isBusy: true, hasPendingHitl: true, lastFrameAt: start,
            now: start.addingTimeInterval(600)))
    }

    func testQueueHeldAfterForceUnlock() {
        XCTAssertTrue(QueueGate.canDrain(
            isBusy: false, hasPendingHitl: false,
            isAnsweringHitl: false, heldAfterForceUnlock: false))
        XCTAssertFalse(QueueGate.canDrain(
            isBusy: false, hasPendingHitl: false,
            isAnsweringHitl: false, heldAfterForceUnlock: true))
        XCTAssertFalse(QueueGate.canDrain(
            isBusy: true, hasPendingHitl: false,
            isAnsweringHitl: false, heldAfterForceUnlock: false))
        XCTAssertFalse(QueueGate.canDrain(
            isBusy: false, hasPendingHitl: true,
            isAnsweringHitl: false, heldAfterForceUnlock: false))
    }
}

// MARK: - Dictation routing / segment splicing (2026-12-30)

final class DictationLogicTests: XCTestCase {
    func testRoute() {
        XCTAssertEqual(DictationLogic.route(activeStt: nil), .onDevice)
        XCTAssertEqual(DictationLogic.route(activeStt: ""), .onDevice)
        XCTAssertEqual(DictationLogic.route(activeStt: "browser"), .onDevice)
        XCTAssertEqual(DictationLogic.route(activeStt: "none"), .disabled)
        XCTAssertEqual(DictationLogic.route(activeStt: "disabled"), .disabled)
        XCTAssertEqual(DictationLogic.route(activeStt: "openai"), .cloud)
        XCTAssertEqual(DictationLogic.route(activeStt: " FunASR "), .cloud)
    }

    func testMergeSegmentsDedupesOverlap() {
        XCTAssertEqual(
            DictationLogic.mergeSegments(confirmed: "", next: "你好"),
            "你好")
        XCTAssertEqual(
            DictationLogic.mergeSegments(confirmed: "你好", next: ""),
            "你好")
        // New segment re-heard the tail of the confirmed text.
        XCTAssertEqual(
            DictationLogic.mergeSegments(
                confirmed: "今天天气不错", next: "天气不错我们去散步"),
            "今天天气不错我们去散步")
        XCTAssertEqual(
            DictationLogic.mergeSegments(
                confirmed: "hello world", next: "world again"),
            "hello world again")
        // No overlap: CJK joins directly, ASCII words get a space.
        XCTAssertEqual(
            DictationLogic.mergeSegments(confirmed: "第一句。", next: "第二句"),
            "第一句。第二句")
        XCTAssertEqual(
            DictationLogic.mergeSegments(confirmed: "hello", next: "again"),
            "hello again")
        // Full re-hearing returns the longer text once.
        XCTAssertEqual(
            DictationLogic.mergeSegments(
                confirmed: "你好", next: "你好世界"),
            "你好世界")
    }

    func testJoinDraft() {
        XCTAssertEqual(DictationLogic.joinDraft(base: "", spoken: "你好"), "你好")
        XCTAssertEqual(
            DictationLogic.joinDraft(base: "前缀", spoken: "你好"), "前缀 你好")
        XCTAssertEqual(
            DictationLogic.joinDraft(base: "前缀 ", spoken: "你好"), "前缀 你好")
    }
}

// MARK: - Device probe / capability states (2026-12-30)

final class DeviceProbeTests: XCTestCase {
    func testParseCall() {
        let data = Data(
            #"{"type":"device_tool_call","call_id":"c1","name":"clipboard.read","input":{}}"#
                .utf8)
        XCTAssertEqual(
            DeviceProbeLogic.parseCall(from: data),
            DeviceProbeLogic.Call(callId: "c1", name: "clipboard.read"))
        XCTAssertNil(DeviceProbeLogic.parseCall(
            from: Data(#"{"type":"dashboard_push","text":"hi"}"#.utf8)))
        XCTAssertNil(DeviceProbeLogic.parseCall(
            from: Data(#"{"type":"device_tool_call","name":"x"}"#.utf8)))
        XCTAssertNil(DeviceProbeLogic.parseCall(from: Data("nope".utf8)))
    }

    func testPresenceStates() {
        XCTAssertEqual(
            DeviceProbeLogic.presence(registered: false, callReceived: false),
            .notProbing)
        XCTAssertEqual(
            DeviceProbeLogic.presence(registered: true, callReceived: false),
            .awaitingCall)
        XCTAssertEqual(
            DeviceProbeLogic.presence(registered: false, callReceived: true),
            .confirmed)
    }

    func testRegisterPayload() {
        let probing = DeviceProbeLogic.registerPayload(probing: true)
        XCTAssertEqual(probing["type"] as? String, "device_tools.register")
        let tools = probing["tools"] as? [[String: Any]]
        XCTAssertEqual(tools?.count, 1)
        XCTAssertEqual(tools?.first?["name"] as? String, "clipboard.read")
        XCTAssertEqual(
            tools?.first?["requires_confirmation"] as? Bool, true)
        let off = DeviceProbeLogic.registerPayload(probing: false)
        XCTAssertEqual((off["tools"] as? [[String: Any]])?.count, 0)
        let refusal = DeviceProbeLogic.refusalPayload(callId: "c9")
        XCTAssertEqual(refusal["type"] as? String, "device_tool_result")
        XCTAssertEqual(refusal["call_id"] as? String, "c9")
        XCTAssertNotNil(refusal["error"] as? String)
    }

    func testCapabilityGreyingCopy() {
        XCTAssertTrue(CapabilityState.unsupported.isGreyed)
        XCTAssertTrue(CapabilityState.unknown.isGreyed)
        XCTAssertFalse(CapabilityState.supported.isGreyed)
        XCTAssertTrue(
            CapabilityState.unsupported
                .greyedCaption(capability: .connectApps)
                .contains("请升级服务端"))
        // Unproven must not read as proven-unsupported.
        XCTAssertFalse(
            CapabilityState.unknown
                .greyedCaption(capability: .connectApps)
                .contains("不支持此功能"))
    }
}

// MARK: - Crash record parsing (2026-12-31)

final class CrashRecordKindTests: XCTestCase {
    private func json(_ text: String) -> Data { Data(text.utf8) }

    func testSignalAndExceptionParsing() {
        XCTAssertEqual(
            CrashRecordKind.parse(
                fileName: "signal-1767139200.json",
                data: json(#"{"type":"signal","signal":"SIGTRAP"}"#)),
            .signal)
        XCTAssertEqual(
            CrashRecordKind.parse(
                fileName: "exception-1767139200.json",
                data: json(
                    #"{"type":"exception","name":"NSInvalidArgumentException","stack":[]}"#
                )),
            .exception)
        // 垃圾数据回退文件名前缀判定
        XCTAssertEqual(
            CrashRecordKind.parse(
                fileName: "signal-1.json", data: json("nope")),
            .signal)
        XCTAssertEqual(
            CrashRecordKind.parse(
                fileName: "exception-1.json", data: json("nope")),
            .exception)
    }

    func testMXDiagnosticParsing() {
        XCTAssertEqual(
            CrashRecordKind.parse(
                fileName: "mx-1-A1B2C3D4.json",
                data: json(#"{"crashDiagnostics":[{"x":1}],"hangDiagnostics":[]}"#)),
            .mxCrash)
        XCTAssertEqual(
            CrashRecordKind.parse(
                fileName: "mx-1-A1B2C3D4.json",
                data: json(#"{"crashDiagnostics":[],"hangDiagnostics":[{"y":2}]}"#)),
            .mxHang)
        // 空载荷与垃圾数据都归为其他诊断
        XCTAssertEqual(
            CrashRecordKind.parse(
                fileName: "mx-1-A1B2C3D4.json",
                data: json(#"{"timestampBegin":1}"#)),
            .mxOther)
        XCTAssertEqual(
            CrashRecordKind.parse(
                fileName: "mx-1-A1B2C3D4.json", data: json("nope")),
            .mxOther)
    }

    func testEpochFromFileName() {
        XCTAssertEqual(
            CrashRecord.epoch(from: "mx-1767139200-AB12CD34.json"),
            1_767_139_200)
        XCTAssertEqual(
            CrashRecord.epoch(from: "signal-1767139200.json"),
            1_767_139_200)
        XCTAssertEqual(CrashRecord.epoch(from: "exception-123.json"), 123)
        XCTAssertNil(CrashRecord.epoch(from: "signal-crash.pending"))
        XCTAssertNil(CrashRecord.epoch(from: "junk"))
    }
}

// MARK: - Markdown parse cache / benchmark (2026-12-31)

final class MarkdownParseCacheTests: XCTestCase {
    /// 合成语料：每条消息 = 标题 + 长段落 + 两条列表项 + 代码块 + 一张表。
    /// 段落长度超过缓存阈值（≥64B），其余内联块均短于阈值。
    private static func makeCorpus(messageCount: Int) -> [String] {
        (0..<messageCount).map { index in
            let paragraph =
                "这是第 \(index) 条消息的正文段落，用于基准测试："
                + String(repeating: "内容行，", count: 12)
                + "结尾。"
            return """
            ### 标题 \(index)
            \(paragraph)
            - 要点甲 \(index)
            - 要点乙 \(index)
            ```swift
            let value = \(index)
            print(value)
            ```
            | 列甲 \(index) | 列乙 \(index) |
            | --- | --- |
            | 值一 \(index) | 值二 \(index) |
            """
        }
    }

    /// 真实渲染路径喂给 attributed(_:) 的内联源文本。
    private static func inlineInputs(of message: String) -> [String] {
        MarkdownText.blocks(of: message).flatMap { block -> [String] in
            switch block {
            case .heading(_, let text): return [text]
            case .paragraph(let text): return [text]
            case .list(let items, _): return items.map(\.text)
            case .quote(let text): return [text]
            case .table(let header, let rows, _):
                return header + rows.flatMap { $0 }
            case .code, .image, .rule: return []
            }
        }
    }

    /// 确定性断言：语料每条消息恰有 1 个超过阈值的内联块（段落），
    /// 冷解析全部未命中、热解析全部命中，计数严格相等（无时间断言，
    /// CI 不抖动）。
    func testColdAndWarmStatistics() {
        MarkdownParseCache.removeAll()
        MarkdownParseCache.resetStatistics()
        let inputs = Self.makeCorpus(messageCount: 100)
            .flatMap(Self.inlineInputs(of:))
        let expectedCacheable = inputs.filter {
            $0.utf8.count >= MarkdownParseCache.minCachedBytes
        }.count
        XCTAssertEqual(expectedCacheable, 100)

        for input in inputs { _ = MarkdownText.attributed(input) }
        XCTAssertEqual(MarkdownParseCache.statistics.misses, expectedCacheable)
        XCTAssertEqual(MarkdownParseCache.statistics.hits, 0)

        for input in inputs { _ = MarkdownText.attributed(input) }
        XCTAssertEqual(MarkdownParseCache.statistics.hits, expectedCacheable)
        XCTAssertEqual(MarkdownParseCache.statistics.misses, expectedCacheable)
    }

    func testShortInputsBypassCache() {
        MarkdownParseCache.removeAll()
        MarkdownParseCache.resetStatistics()
        let short = "短文本"
        _ = MarkdownText.attributed(short)
        _ = MarkdownText.attributed(short)
        XCTAssertEqual(MarkdownParseCache.statistics.hits, 0)
        XCTAssertEqual(MarkdownParseCache.statistics.misses, 0)
    }

    /// 千条合成基准：冷 = 千条消息首屏解析（每轮清缓存），
    /// 热 = 滚动重渲染（缓存全命中）。measure 仅记录耗时供对比，
    /// 不做时间断言。
    func testBenchmarkColdVsWarmParse() {
        let inputs = Self.makeCorpus(messageCount: 1000)
            .flatMap(Self.inlineInputs(of:))

        measure {
            MarkdownParseCache.removeAll()
            for input in inputs { _ = MarkdownText.attributed(input) }
        }
        measure {
            for input in inputs { _ = MarkdownText.attributed(input) }
        }
    }
}

// MARK: - Upload size gate (2026-12-31)

final class UploadGateTests: XCTestCase {
    private let mb = 1024 * 1024

    func testPassesWhenLimitUnknownOrInvalid() {
        // fail-open：端点缺失 / 请求失败 / 服务端给 0 → 不拦截
        XCTAssertNil(
            ChatViewModel.uploadRejectionMessage(dataBytes: 5 * mb, maxUploadBytes: nil))
        XCTAssertNil(
            ChatViewModel.uploadRejectionMessage(dataBytes: 5 * mb, maxUploadBytes: 0))
        XCTAssertNil(
            ChatViewModel.uploadRejectionMessage(
                dataBytes: 5 * mb, maxUploadBytes: -8 * mb))
    }

    func testPassesAtOrBelowLimit() {
        XCTAssertNil(
            ChatViewModel.uploadRejectionMessage(
                dataBytes: 25 * mb, maxUploadBytes: 25 * mb))
        XCTAssertNil(
            ChatViewModel.uploadRejectionMessage(
                dataBytes: 1, maxUploadBytes: mb))
    }

    func testRejectsAboveLimitWithMBCaption() {
        let message = ChatViewModel.uploadRejectionMessage(
            dataBytes: 25 * mb + 1, maxUploadBytes: 25 * mb)
        XCTAssertEqual(message, "文件超过服务端上传限制 25 MB，未添加。")
    }

    func testSubMegaByteLimitStillNamesOneMB() {
        // bytes 上限不足 1 MB 时文案至少报 1 MB，不显示 0 MB
        let message = ChatViewModel.uploadRejectionMessage(
            dataBytes: 1024, maxUploadBytes: 512 * 1024)
        XCTAssertEqual(message, "文件超过服务端上传限制 1 MB，未添加。")
    }
}

// MARK: - Dual-channel routing logic (2026-12-31)

final class ServerProfileLogicTests: XCTestCase {
    private static func probed(
        _ intranetOk: Bool,
        _ extranetOk: Bool
    ) -> [ChannelKind: ChannelProbeResult] {
        [
            .intranet: intranetOk
                ? .reachable(.intranet, latencyMS: 5)
                : .failed(.intranet, errorText: "无法连接"),
            .extranet: extranetOk
                ? .reachable(.extranet, latencyMS: 50)
                : .failed(.extranet, errorText: "无法连接"),
        ]
    }

    private static func route(
        _ mode: ChannelMode,
        configured: [ChannelKind] = [.intranet, .extranet],
        probed: [ChannelKind: ChannelProbeResult],
        current: ChannelKind?
    ) -> ChannelKind? {
        ServerProfileLogic.route(
            mode: mode, configured: configured, probed: probed, current: current)
    }

    func testRouteAutoPrefersIntranet() {
        XCTAssertEqual(
            Self.route(.auto, probed: Self.probed(true, true), current: .extranet),
            .intranet)
        // 目标 == current → nil（不重连）
        XCTAssertNil(
            Self.route(.auto, probed: Self.probed(true, true), current: .intranet))
    }

    func testRouteFallsBackToExtranetWhenIntranetDown() {
        XCTAssertEqual(
            Self.route(.auto, probed: Self.probed(false, true), current: .intranet),
            .extranet)
    }

    func testRouteKeepsCurrentWhenAllDown() {
        // 全不通 → nil：保持当前连接、离线渲染，不产生切换决策
        XCTAssertNil(
            Self.route(.auto, probed: Self.probed(false, false), current: .extranet))
        XCTAssertNil(
            Self.route(.auto, probed: Self.probed(false, false), current: nil))
    }

    func testRouteIgnoresProbeInLockedMode() {
        // 锁定模式无视探测结果（失败也返回锁定通道，由调用方报不可用）
        XCTAssertEqual(
            Self.route(.extranet, probed: Self.probed(true, false), current: .intranet),
            .extranet)
        XCTAssertNil(
            Self.route(.extranet, probed: Self.probed(true, false), current: .extranet))
    }

    func testRouteSkipsUnconfiguredChannels() {
        // 外网未配置 → 即便内网不通也不能选外网
        XCTAssertNil(
            Self.route(
                .auto, configured: [.intranet],
                probed: Self.probed(false, true), current: nil))
    }

    func testGuessChannelPrivateIPv4Ranges() {
        for host in ["10.0.0.1", "10.255.255.255", "172.16.0.1", "172.31.255.255",
                     "192.168.5.15", "100.64.0.1", "100.127.255.255", "127.0.0.1"] {
            XCTAssertEqual(
                ServerProfileLogic.guessChannel(host: host), .intranet, host)
        }
        // 越界归公网
        for host in ["100.128.0.1", "172.32.0.1", "172.15.0.1", "11.0.0.1"] {
            XCTAssertEqual(
                ServerProfileLogic.guessChannel(host: host), .extranet, host)
        }
    }

    func testGuessChannelHostnamesAndIPv6() {
        XCTAssertEqual(ServerProfileLogic.guessChannel(host: "nas"), .intranet)
        XCTAssertEqual(ServerProfileLogic.guessChannel(host: "foo.local"), .intranet)
        XCTAssertEqual(ServerProfileLogic.guessChannel(host: "localhost"), .intranet)
        XCTAssertEqual(ServerProfileLogic.guessChannel(host: "::1"), .intranet)
        XCTAssertEqual(ServerProfileLogic.guessChannel(host: "fd00::5"), .intranet)
        XCTAssertEqual(
            ServerProfileLogic.guessChannel(host: "octop.example.com"), .extranet)
        XCTAssertEqual(
            ServerProfileLogic.guessChannel(host: "8.8.8.8"), .extranet)
        XCTAssertEqual(ServerProfileLogic.guessChannel(host: ""), .extranet)
    }

    func testNeedsPlaintextWarning() {
        XCTAssertTrue(ServerProfileLogic.needsPlaintextWarning(
            kind: .extranet, urlString: "http://octop.example.com"))
        XCTAssertFalse(ServerProfileLogic.needsPlaintextWarning(
            kind: .extranet, urlString: "https://octop.example.com"))
        // 内网明文不提示（局域网无中间链路威胁模型）
        XCTAssertFalse(ServerProfileLogic.needsPlaintextWarning(
            kind: .intranet, urlString: "http://192.168.5.15:18088"))
    }

    func testMigratingClassifiesLegacyAddress() {
        let legacy = ServerProfile.migrating(
            legacyBaseURLString: "http://192.168.5.15:18088", id: UUID())
        XCTAssertEqual(legacy.intranetURL, "http://192.168.5.15:18088")
        XCTAssertNil(legacy.extranetURL)
        XCTAssertEqual(legacy.mode, .auto)
        XCTAssertEqual(legacy.name, "192.168.5.15")

        let external = ServerProfile.migrating(
            legacyBaseURLString: "octop.example.com", id: UUID())
        XCTAssertNil(external.intranetURL)
        XCTAssertEqual(external.extranetURL, "https://octop.example.com")
        XCTAssertEqual(external.name, "octop.example.com")
    }

    func testProfilePersistenceRoundTrip() {
        let suite = "test.serverprofile.roundtrip"
        UserDefaults().removePersistentDomain(forName: suite)
        let defaults = UserDefaults(suiteName: suite)!
        let profile = ServerProfile(
            id: UUID(), name: "nas",
            intranetURL: "http://192.168.5.15:18088",
            extranetURL: "https://octop.example.com", mode: .extranet)
        ServerProfile.save(profile, defaults: defaults)
        XCTAssertEqual(ServerProfile.load(defaults: defaults), profile)
    }
}

// MARK: - Channel monitor failure counting & cooldown (2026-12-31)

@MainActor
final class ChannelMonitorTests: XCTestCase {
    private static let testProfile = ServerProfile(
        id: UUID(), name: "test",
        intranetURL: "http://192.168.5.15:18088",
        extranetURL: "https://octop.example.com")

    private func makeMonitor(
        probe: @escaping @MainActor (ChannelKind, URL) async -> ChannelProbeResult,
        cooldownSeconds: Double = 0
    ) -> ChannelMonitor {
        ChannelMonitor(
            probe: probe,
            debounceSeconds: 0.01,
            cooldownSeconds: cooldownSeconds,
            transportFailureThreshold: 2,
            socketFailureThreshold: 3)
    }

    func testTransportFailuresTriggerProbe() async throws {
        var probeCount = 0
        let probed = expectation(description: "both channels probed")
        let monitor = makeMonitor { kind, _ in
            probeCount += 1
            if probeCount == 2 { probed.fulfill() }
            return .reachable(kind, latencyMS: 5)
        }
        monitor.attach(profile: Self.testProfile, current: .intranet)
        monitor.noteTransportResult(false)
        monitor.noteTransportResult(false)
        try await fulfillment(of: [probed], timeout: 2)
    }

    func testTransportSuccessResetsCounter() async throws {
        var probeCount = 0
        let monitor = makeMonitor { kind, _ in
            probeCount += 1
            return .reachable(kind, latencyMS: 5)
        }
        monitor.attach(profile: Self.testProfile, current: .intranet)
        monitor.noteTransportResult(false)
        monitor.noteTransportResult(true)   // 清零
        monitor.noteTransportResult(false)  // 计数 1，未达阈值
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(probeCount, 0)
    }

    func testSocketFailuresTriggerProbe() async throws {
        var probeCount = 0
        let probed = expectation(description: "probe after 3 socket failures")
        let monitor = makeMonitor { kind, _ in
            probeCount += 1
            if probeCount >= 1 { probed.fulfill() }
            return .reachable(kind, latencyMS: 5)
        }
        monitor.attach(profile: Self.testProfile, current: .intranet)
        monitor.noteSocketReconnectFailure(attempt: 1)
        monitor.noteSocketReconnectFailure(attempt: 2)
        monitor.noteSocketReconnectFailure(attempt: 3)
        try await fulfillment(of: [probed], timeout: 2)
    }

    func testCooldownSuppressesAutoDecisionManualBypasses() async throws {
        var decisions: [ChannelKind] = []
        var probeCount = 0
        let manualDecision = expectation(description: "manual decision")
        let monitor = makeMonitor(
            probe: { kind, _ in
                probeCount += 1
                return .reachable(kind, latencyMS: 5)
            },
            cooldownSeconds: 0.3)
        monitor.attach(profile: Self.testProfile, current: .extranet)
        monitor.onRouteDecision = { kind, reason in
            decisions.append(kind)
            if reason == .manual { manualDecision.fulfill() }
        }
        monitor.probeNow(reason: .manual)
        try await fulfillment(of: [manualDecision], timeout: 2)
        XCTAssertEqual(decisions, [.intranet])

        // 冷却期内自动决策不发射（模拟自动切换后 current 回填又复位）
        monitor.setCurrentChannel(.intranet)
        monitor.setCurrentChannel(.extranet)
        monitor.probeNow(reason: .pathChange)
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(decisions.count, 1)

        // 等冷却期（0.3s）走完再探，保证自动决策必然放行——
        // 不依赖前序 fulfillment 与 sleep 的执行快慢
        try await Task.sleep(nanoseconds: 400_000_000)

        // 冷却期过后自动决策照常发射
        let autoDecision = expectation(description: "auto decision after cooldown")
        monitor.onRouteDecision = { kind, reason in
            decisions.append(kind)
            if reason == .pathChange { autoDecision.fulfill() }
        }
        monitor.probeNow(reason: .pathChange)
        try await fulfillment(of: [autoDecision], timeout: 3)
        XCTAssertEqual(decisions.count, 2)
    }

    func testLockedChannelFailureFiresUnavailableButNoSwitch() async throws {
        var decisions: [ChannelKind] = []
        let unavailable = expectation(description: "locked channel unavailable")
        // 锁定模式的 profile：route 返回锁定通道（== current，无切换），
        // 同时探测失败触发 onChannelUnavailable（F11）
        let lockedProfile = ServerProfile(
            id: UUID(), name: "locked",
            intranetURL: "http://192.168.5.15:18088",
            extranetURL: "https://octop.example.com",
            mode: .intranet)
        let monitor = makeMonitor { kind, _ in
            .failed(kind, errorText: "无法连接")
        }
        monitor.attach(profile: lockedProfile, current: .intranet)
        monitor.onRouteDecision = { kind, _ in decisions.append(kind) }
        monitor.onChannelUnavailable = { _ in unavailable.fulfill() }
        monitor.probeNow(reason: .manual)
        try await fulfillment(of: [unavailable], timeout: 2)
        // 锁定通道 == current：无切换决策，只报不可用（F11）
        XCTAssertTrue(decisions.isEmpty)
    }

    func testProbeFoldingRunsFollowUpProbe() async throws {
        // 探测进行中到达的新请求折叠为一次完成后补探（probeNow 契约）
        var probeCount = 0
        var release: CheckedContinuation<Void, Never>?
        let firstSuspended = expectation(description: "first probe suspended")
        let followUpDone = expectation(description: "folded probe ran")
        let monitor = makeMonitor { kind, _ in
            probeCount += 1
            if probeCount == 1 {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    release = cont
                }
                // 注册后续行（resume 才安全释放）之后再放行测试侧
                firstSuspended.fulfill()
                return .reachable(kind, latencyMS: 5)
            }
            if probeCount == 4 {
                followUpDone.fulfill()
            }
            return .reachable(kind, latencyMS: 5)
        }
        monitor.attach(profile: Self.testProfile, current: .intranet)
        monitor.probeNow(reason: .pathChange)
        try await fulfillment(of: [firstSuspended], timeout: 2)
        monitor.probeNow(reason: .manual)
        release?.resume()
        try await fulfillment(of: [followUpDone], timeout: 2)
        XCTAssertEqual(probeCount, 4)
    }

    func testAllChannelsDownKeepsCurrent() async throws {
        var decisions: [ChannelKind] = []
        var probeCount = 0
        let probed = expectation(description: "both channels probed")
        let monitor = makeMonitor { kind, _ in
            probeCount += 1
            if probeCount == 2 { probed.fulfill() }
            return .failed(kind, errorText: "无法连接")
        }
        monitor.attach(profile: Self.testProfile, current: .extranet)
        monitor.onRouteDecision = { kind, _ in decisions.append(kind) }
        monitor.probeNow(reason: .manual)
        try await fulfillment(of: [probed], timeout: 2)
        try? await Task.sleep(nanoseconds: 150_000_000)
        // 全不通 → 保持 current + 离线渲染，无切换
        XCTAssertTrue(decisions.isEmpty)
    }
}

// MARK: - Cache scope uses profile id, not channel URL (2026-12-31)

final class CacheScopeIsolationTests: XCTestCase {
    func testScopeStableAcrossChannelURLs() {
        // 同一 profile.id：内网/外网地址不同 → scope 相同（§6.2）
        let id = UUID()
        let scope = CacheKey.scope(
            server: id.uuidString, userID: "user-1", username: "alice")
        let again = CacheKey.scope(
            server: id.uuidString, userID: "user-1", username: "alice")
        XCTAssertEqual(scope, again)
    }

    func testScopeExcludesURLFragments() {
        let scope = CacheKey.scope(
            server: UUID().uuidString, userID: "user-1", username: "alice")
        XCTAssertFalse(scope.contains("192.168"))
        XCTAssertFalse(scope.contains("example.com"))
        XCTAssertFalse(scope.contains("http"))
    }

    func testDifferentProfileIDsIsolate() {
        XCTAssertNotEqual(
            CacheKey.scope(server: UUID().uuidString, userID: "u1", username: "a"),
            CacheKey.scope(server: UUID().uuidString, userID: "u1", username: "a"))
    }
}

// MARK: - Octopus avatar catalogue / persistence / assignment

final class OctopusAvatarCatalogTests: XCTestCase {
    func testCatalogueHas36UniqueStylesInThreeGroupsOf12() {
        XCTAssertEqual(OctopusAvatarCatalog.groups.count, 3)
        for group in OctopusAvatarCatalog.groups {
            XCTAssertEqual(group.ids.count, 12, group.title)
        }
        let all = OctopusAvatarCatalog.allIDs
        XCTAssertEqual(all.count, 36)
        XCTAssertEqual(Set(all).count, 36)
        XCTAssertEqual(OctopusAvatarCatalog.defaultID, "classic")
        XCTAssertTrue(all.contains(OctopusAvatarCatalog.defaultID))
        for id in all {
            XCTAssertFalse(
                OctopusAvatarCatalog.displayName(for: id).isEmpty)
            XCTAssertEqual(
                OctopusAvatarCatalog.resourceName(for: id),
                "octop-" + id)
        }
    }

    func testResolveFallsBackToClassic() {
        XCTAssertEqual(OctopusAvatarCatalog.resolve(nil), "classic")
        XCTAssertEqual(OctopusAvatarCatalog.resolve(""), "classic")
        XCTAssertEqual(
            OctopusAvatarCatalog.resolve("no-such-style"), "classic")
        XCTAssertEqual(OctopusAvatarCatalog.resolve("hanfu"), "hanfu")
    }

    func testStorageKeyIsolatedPerAccountScope() {
        let alice = OctopusAvatarCatalog.scope(
            profileID: "profile-1", username: "alice")
        let bob = OctopusAvatarCatalog.scope(
            profileID: "profile-1", username: "bob")
        let otherServer = OctopusAvatarCatalog.scope(
            profileID: "profile-2", username: "alice")
        XCTAssertNotEqual(
            OctopusAvatarCatalog.storageKey(scope: alice),
            OctopusAvatarCatalog.storageKey(scope: bob))
        XCTAssertNotEqual(
            OctopusAvatarCatalog.storageKey(scope: alice),
            OctopusAvatarCatalog.storageKey(scope: otherServer))
        // Same account + server (either channel) → same key.
        XCTAssertEqual(
            OctopusAvatarCatalog.storageKey(scope: alice),
            OctopusAvatarCatalog.storageKey(scope:
                OctopusAvatarCatalog.scope(
                    profileID: "profile-1", username: "alice")))
    }

    func testExpertAssignmentStableAndFromSkinGroup() {
        let first = OctopusAvatarCatalog.assignedID(
            forExpertID: "expert-42")
        let again = OctopusAvatarCatalog.assignedID(
            forExpertID: "expert-42")
        XCTAssertEqual(first, again)
        XCTAssertTrue(OctopusAvatarCatalog.skinIDs.contains(first))
        XCTAssertEqual(
            OctopusAvatarCatalog.assignedID(forExpertID: nil), "classic")
        XCTAssertEqual(
            OctopusAvatarCatalog.assignedID(forExpertID: ""), "classic")
        // Assignment spreads across the skin pool, not one style.
        let assigned = Set((0..<24).map {
            OctopusAvatarCatalog.assignedID(forExpertID: "expert-\($0)")
        })
        XCTAssertGreaterThan(assigned.count, 4)
    }
}

// MARK: - Avatar upload / crop / sync priority

final class AvatarSyncTests: XCTestCase {
    func testUploadContractFieldsAndPath() {
        XCTAssertEqual(AvatarSync.uploadPath, "/api/auth/me/avatar")
        XCTAssertEqual(AvatarSync.uploadFieldName, "file")
        XCTAssertEqual(AvatarSync.customFilename, "avatar.jpg")
        XCTAssertEqual(AvatarSync.customMimeType, "image/jpeg")
        XCTAssertEqual(AvatarSync.octopusMimeType, "image/png")
        XCTAssertEqual(
            AvatarSync.octopusFilename(id: "hanfu"), "octop-hanfu.png")
        XCTAssertEqual(AvatarSync.maxUploadBytes, 5 * 1024 * 1024)
        // Cropped output is far under the server cap by design.
        XCTAssertLessThan(
            AvatarCropMath.outputSide * AvatarCropMath.outputSide,
            AvatarSync.maxUploadBytes)
    }

    func testFailureClassificationAndDegradation() {
        XCTAssertEqual(
            AvatarSync.classify(APIError(
                status: 404, code: "HTTP_404", message: "")),
            .unsupported)
        XCTAssertEqual(
            AvatarSync.classify(APIError(
                status: 405, code: "HTTP_405", message: "")),
            .unsupported)
        XCTAssertEqual(
            AvatarSync.classify(APIError(
                status: 413, code: "AVATAR_TOO_LARGE", message: "")),
            .tooLarge)
        XCTAssertEqual(
            AvatarSync.classify(APIError(
                status: 400, code: "AVATAR_INVALID", message: "")),
            .invalid)
        XCTAssertEqual(
            AvatarSync.classify(APIError(
                status: 0, code: "NETWORK", message: "offline")),
            .network)
        XCTAssertEqual(
            AvatarSync.Failure.unsupported.toastText,
            "当前服务端不支持上传，已保存在本机")
    }

    func testDisplaySourcePriority() {
        // Server avatar (last synced choice) wins on launch.
        XCTAssertEqual(
            AvatarSync.source(
                serverAvatarURL: "/api/users/1/avatar?v=2",
                hasLocalCustom: true, hasLocalOctopus: true),
            .server)
        // Old server degradation: local custom > local octopus.
        XCTAssertEqual(
            AvatarSync.source(
                serverAvatarURL: nil,
                hasLocalCustom: true, hasLocalOctopus: true),
            .localCustom)
        XCTAssertEqual(
            AvatarSync.source(
                serverAvatarURL: "",
                hasLocalCustom: false, hasLocalOctopus: true),
            .localOctopus)
        XCTAssertEqual(
            AvatarSync.source(
                serverAvatarURL: nil,
                hasLocalCustom: false, hasLocalOctopus: false),
            .initial)
    }

    func testLocalCustomFilenameIsolatedAndSanitized() {
        let alice = AvatarSync.localCustomFilename(
            scope: "profile-1.alice")
        let bob = AvatarSync.localCustomFilename(
            scope: "profile-1.bob")
        XCTAssertNotEqual(alice, bob)
        XCTAssertFalse(alice.contains("/"))
        XCTAssertTrue(alice.hasSuffix(".jpg"))
    }

    func testCropSourceRectSquareInsideImage() {
        // Landscape image, no pan/zoom: centred square.
        let rect = AvatarCropMath.sourceRect(
            imageSize: CGSize(width: 4000, height: 3000),
            cropSide: 320, scale: 1, offset: .zero)
        XCTAssertEqual(rect.width, rect.height, accuracy: 0.001)
        XCTAssertEqual(rect.height, 3000, accuracy: 0.001)
        XCTAssertEqual(rect.minX, 500, accuracy: 0.001)
        XCTAssertEqual(rect.minY, 0, accuracy: 0.001)
    }

    func testCropPanAndZoomClampedToCoverage() {
        // Extreme pan is clamped so the box stays covered.
        let rect = AvatarCropMath.sourceRect(
            imageSize: CGSize(width: 1000, height: 1000),
            cropSide: 320, scale: 2,
            offset: CGSize(width: 10000, height: -10000))
        XCTAssertGreaterThanOrEqual(rect.minX, 0)
        XCTAssertGreaterThanOrEqual(rect.minY, 0)
        XCTAssertLessThanOrEqual(rect.maxX, 1000.001)
        XCTAssertLessThanOrEqual(rect.maxY, 1000.001)
        XCTAssertEqual(rect.width, 500, accuracy: 0.001)
        XCTAssertEqual(AvatarCropMath.clampedScale(0.5), 1)
        XCTAssertEqual(
            AvatarCropMath.clampedScale(99),
            AvatarCropMath.maxScale)
    }

    func testCropOutputIs512JPEG() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: 800, height: 600), format: format)
        let image = renderer.image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        }
        let data = try XCTUnwrap(AvatarCropMath.jpegData(
            image: image, cropSide: 320, scale: 1, offset: .zero))
        // JPEG magic bytes.
        XCTAssertTrue(data.starts(with: [0xFF, 0xD8]))
        let decoded = try XCTUnwrap(UIImage(data: data))
        XCTAssertEqual(decoded.size.width, 512, accuracy: 0.001)
        XCTAssertEqual(decoded.size.height, 512, accuracy: 0.001)
        XCTAssertLessThan(data.count, AvatarSync.maxUploadBytes)
    }
}
