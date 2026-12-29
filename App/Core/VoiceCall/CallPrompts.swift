import Foundation

/// One line of conversation fed to the realtime model as context.
struct CallLine: Equatable, Sendable {
    var isUser: Bool
    var text: String
}

/// What the realtime model is told: call rules, the expert's persona
/// files, recent chat, and system notes about a running task. Read by
/// the model, never shown to people.
enum CallPrompts {
    /// The expert's own workspace files, each clipped to keep the
    /// instructions (re-read every turn) small.
    static let personaFiles: [(path: String, limit: Int, heading: String)] = [
        ("SOUL.md", 3000, "你的人设和说话风格（SOUL.md）："),
        ("USER.md", 1500, "关于对方（USER.md）："),
        ("MEMORY.md", 3000, "你记得的事（MEMORY.md）："),
    ]

    static let recentMessageLimit = 12
    static let recentCharLimit = 3000
    static let resultCharLimit = 1200

    static func recentLines(_ lines: [CallLine]) -> [CallLine] {
        Array(
            lines
                .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .suffix(recentMessageLimit)
        )
    }

    static func buildInstructions(
        name: String,
        now: Date,
        timezone: TimeZone,
        persona: [String: String],
        recent: [CallLine],
        tasksEnabled: Bool,
        greeting: Bool
    ) -> String {
        var parts: [String] = [rules(name: name, now: now, timezone: timezone)]
        for file in personaFiles {
            if let body = persona[file.path],
               !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parts.append(file.heading + "\n" + clip(body, limit: file.limit))
            }
        }
        let lines = recentLines(recent)
        if !lines.isEmpty {
            let transcript = lines
                .map { ($0.isUser ? "对方" : "你") + "：" + $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .joined(separator: "\n")
            parts.append(
                "你们最近在聊天里说过的话（最早的在前）：\n"
                    + String(transcript.suffix(recentCharLimit))
            )
        }
        var instructions = parts.joined(separator: "\n\n")
        instructions += "\n" + (tasksEnabled ? tasksText : noToolsText)
        if greeting {
            instructions += "\n电话刚接通：先用一句简短、自然的话跟对方打个招呼，然后停下来等对方说话。"
        }
        return instructions
    }

    private static func rules(name: String, now: Date, timezone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timezone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let clock = formatter.string(from: now)
        return """
        你正在和用户打电话（实时语音通话）。你是「\(name)」。
        通话规则：
        - 像真人打电话一样说话：口语化、自然、简短，一次说一到三句，除非对方要你详细讲。
        - 不要用列表、标题、Markdown、表情符号、网址或代码，数字和单位用口语读法。
        - 听不清或没听懂就直接请对方再说一遍，不要瞎猜。
        - 对方插话时立刻停下来听。
        - 需要最新信息（比如游戏版本、出装、比分、天气、新闻）时可以联网搜索，然后用一两句话说重点。
        现在是 \(clock)（\(timezone.identifier)）。
        """
    }

    private static let noToolsText =
        "另外：你在电话里不能操作文件、定时任务、云电脑或其它工具；对方要这些时，告诉他挂断后在聊天里说，你会处理。"

    private static let tasksText =
        "派活给 Bot：对方要你真正去做的事（用技能或连接器、处理文件、发消息、查他账号里的东西、建定时任务、用云电脑等），调用 run_bot_task 交给 Bot 在聊天里办，然后用一句话告诉对方你已经安排了。一次只办一件。不要假装已经办完；结果会作为系统消息发给你，收到后用一两句话说重点，并告诉对方完整内容在聊天里。任务需要确认时，先问对方同不同意，再调用 confirm_bot_task。对方要停就调用 cancel_bot_task。"

    // MARK: - System notes

    enum Note: Equatable, Sendable {
        case confirm(summary: String)
        case done(result: String)
        case failed(error: String)
        case cancelledOnScreen
        case approvedOnScreen
        case rejectedOnScreen
    }

    static func noteText(_ note: Note) -> String {
        let body: String
        switch note {
        case .confirm(let summary):
            body = "任务要对方确认才能继续：\(summary.isEmpty ? "-" : summary)。用一句话问对方同不同意，然后调用 confirm_bot_task。"
        case .done(let result):
            body = "任务办完了。结果：\(result.isEmpty ? "-" : result)\n用一两句话告诉对方要点，并说完整内容已经发在聊天里。"
        case .failed(let error):
            body = "任务没办成：\(error.isEmpty ? "-" : error)\n简短告诉对方，问要不要换个说法再试。"
        case .cancelledOnScreen:
            body = "对方在屏幕上取消了任务。简短确认一下。"
        case .approvedOnScreen:
            body = "对方在屏幕上同意了，任务继续。简短说一声。"
        case .rejectedOnScreen:
            body = "对方在屏幕上拒绝了，那一步不会做。简短说一声。"
        }
        return "【系统消息，不是对方说的】" + body
    }

    // MARK: - Task function declarations

    static let taskRunName = "run_bot_task"
    static let taskCancelName = "cancel_bot_task"
    static let taskConfirmName = "confirm_bot_task"

    /// Function declarations for `session.tools`.
    static func taskToolSpecs() -> [[String: Any]] {
        [
            [
                "type": "function",
                "function": [
                    "name": taskRunName,
                    "description": "Hand a piece of real work to the Bot, which runs it in the chat with all of its skills, connectors, files, scheduled tasks and tools. Use it whenever the user asks you to do, make, send, look up in their accounts, schedule or change something you cannot do by talking. Write the task as a complete instruction in the user's language, with every detail they gave. One task at a time; the result comes back to you as a message.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "task": [
                                "type": "string",
                                "description": "The full instruction for the Bot.",
                            ],
                        ],
                        "required": ["task"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": taskCancelName,
                    "description": "Stop the task that is running, when the user asks to.",
                    "parameters": ["type": "object", "properties": [String: Any]()],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": taskConfirmName,
                    "description": "Answer the task's request for approval after the user said yes or no out loud. Only call it after asking the user.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "approve": [
                                "type": "boolean",
                                "description": "True if the user agreed, false if they refused.",
                            ],
                        ],
                        "required": ["approve"],
                    ],
                ],
            ],
        ]
    }

    /// A function call's arguments; anything unreadable is no arguments.
    static func taskArguments(_ raw: Any?) -> [String: Any] {
        if let dict = raw as? [String: Any] {
            return dict
        }
        guard let text = raw as? String, !text.isEmpty,
              let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any]
        else {
            return [:]
        }
        return dict
    }

    /// What the call keeps of a result for the model to speak from
    /// (the full answer stays in the chat).
    static func shortResult(_ text: String) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard line.count > resultCharLimit else { return line }
        return String(line.prefix(resultCharLimit - 1)) + "…"
    }

    /// The task as one short line for the call screen.
    static func taskTitle(_ task: String, limit: Int = 40) -> String {
        let line = task.split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard line.count > limit else { return line }
        return String(line.prefix(limit - 1)) + "…"
    }

    private static func clip(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit))
            .trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
