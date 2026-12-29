# Octop iOS 原生客户端 — 接口清单（草案）

> 来源：HellyW/OctopBot alpha.84（Expo/RN）`docs/api-contract.md`（钉 Octop 1.0.3b4）
> + `src/core/api/*`、`src/core/chat/chat-socket.ts` 代码核对（2026-12-29）。
> 契约细节以原 `api-contract.md` 为准；本文是原生重写时的模块划分与取舍清单。
> 待核对：目标服务端实际版本（现网 v1.0.3 实例）与 1.0.3b4 契约的差异，
> 需连真机服务端用 `GET /api/openapi.json`（需 enable_api_docs）或逐接口冒烟确认。

## 通用约定

- Base URL 用户运行时配置（自托管），禁止硬编码；支持子路径前缀、http 明文需用户确认。
- 鉴权：`Authorization: Bearer <JWT>`；WS 用 `?token=`；HTTP 亦可 `?access_token=`。
- 滑动续期：剩余寿命 < 2/3 TTL 时响应头 `X-Octop-Access-Token` 带新 token，客户端替换存储，无 refresh 接口。改密/MFA 注册使旧 token 失效。
- 错误信封：`{error:{code,message,details}}`；无此路由时 FastAPI 裸 `{"detail":…}` 404/405 —— 客户端据此判定「旧服务端不支持」并隐藏入口（providers/usage/cron-runs 等）。
- 会话恢复：启动 `GET /api/auth/me` 验 token；仅 401 / 403 USER_DISABLED 结束会话，网络错误/5xx 保留会话+缓存资料、后台重试。
- WS 握手被拒常表现为无码 1006（服务端 accept 前关 4001/4003/4404）：拒绝后用 HTTP 探因（chat 查 agent、session 查 /me）再决定登出/关闭/重试。

## 接口模块（按原生 Swift 包划分建议）

### 1. Auth / 会话
- `GET /api/health`（公开，登录前校验服务器地址；含 setup_required 判定）
- `GET /api/auth/captcha` → `{provider, site_key?}`（slider 为本地拖动、无 site_key）
- `POST /api/auth/login` `{username,password,captcha_token?}` → token+user，或 MFA 挑战 `{mfa_required,mfa_token(300s),methods,user_hint}`
- `POST /api/auth/mfa/verify`；`GET/PATCH /api/auth/me`；`POST /api/auth/logout`(204)；`POST /api/auth/change-password` → 204+新 token 头
- 头像：`/api/users/{id}/avatar`、`/api/agents/{id}/avatar.png|svg`（代码在用，契约未单列）

### 2. Agents / Experts / Teams / Bridge
- `GET /api/agents?scope=mine|all`（mine=自有+共享）；`POST /api/agents`；`GET/PATCH/DELETE /api/agents/{id}`
- `POST /api/agents/{id}/start|stop|reload|read`；`GET /api/agents/{id}/status`；`GET/PUT /api/agents/{id}/tool-settings`
- `GET /api/agents/{id}/chat/welcome`（main 无此端点 404，需本地兜底建议）
- Experts：`GET /api/experts`、`GET /api/experts/{id}`、`GET /api/experts/hub?q&scene`、`POST /api/experts/hub/{slug}/install`、`POST /api/agents/from-expert/{expert_id}`（空 name+agent_id=幂等 ensure）、published 系列
- Teams：`GET/POST /api/teams`、`GET/PATCH/DELETE /api/teams/{id}`；聊天复用 agents WS，成员消息带 agent_id、收尾带 team_wrapup
- Bridge（云协作）：`GET /api/bridge/connections`、`GET /api/bridge/connections/{id}/agents`（shadow id `bridge:{conn}:{remote}`，路径需 percent-encode）；名册=本地 mine + 各 connected 链专家去重，bridge 失败不拖垮名册、单链 6s 超时跳过

### 3. Threads / History
- `GET /api/agents/{id}/threads?limit=50`（pinned→recency；时间 epoch 秒）
- `POST …/threads` 201；`PATCH …/session {thread_id}` 重绑 dashboard 会话
- `GET …/threads/{tid}/history?limit&offset`（limit 1..200；cursor 被忽略、next_cursor 恒 null，只按 offset 翻页；每行都计数含 tool 行，下一页 offset+limit；history_loading 时按 hint 轮询 ≤20 次；hitl_pending 恢复审批卡；turn_active 表示服务端仍在流式）
- `PATCH …/threads/{tid}` {title,pinned,model_ref,reasoning_mode,conversation_mode,hitl_policy}
- `DELETE …/threads/{tid}`（流式中 409 THREAD_TURN_ACTIVE）；`POST …/read|cancel|fork`；`GET …/history/export`
- 分享（契约未单列、代码在用）：`GET/POST/DELETE …/threads/{tid}/share` → `{active,share_id,created_at}`，POST `{rotate:false}` 幂等取链

### 4. Chat WebSocket（核心）
`WS /api/agents/{id}/chat/ws?token=`
- 客户端帧：`user_turn`（text|messages、thread_id、model、reasoning_mode/effort、conversation_mode ask|plan|craft、knowledge_base_ids、mcp_servers、skills、delivery auto|steer|follow_up、client_pending_id、expected_turn_id；附件必须嵌 messages[].content，顶层 attachments 会被丢弃）、`ping`、`subscribe{thread_id}`（回 turn_status）、`cancel`、`steer_remove`
- 服务端帧：`turn.started/resumed/ended`、`user` 回显、`token`/`reasoning` 增量、`tool_call_chunk`（args 为 partial-JSON 增量）、`tool_result`、`state_update`、`hitl_required`、`done`（error 后必跟 done）、`error`、`thread_title`、`attachment`、steer 系列 ack/queued/drained/discarded/removed/queue_snapshot/rejected
- 忙碌规则：busy 时 auto=steer（需 client_pending_id）、follow_up 被拒、HITL 待答时新 steer 被拒；busy 以 turn.ended 为准（done 先到、turn 未释放）；断线不取消 turn
- 助手发文件：attachment 帧 / history 文件块；图片走 `media/preview?source=`，其他走 `workspace/download?path=`，均需 JWT；inline base64 兜底

### 5. HITL 恢复（SSE）
`POST /api/agents/{id}/chat/hitl/resume {thread_id,decisions[],pending_id?}` → text/event-stream，事件名 chunk、帧同 WS、以 done 结尾。decisions 数必须等于 action_requests 数；ask_user_question 用 respond（message ≤8000，多题 `Answered: a; b`）。断流不停止 turn；重复 resume 同 pending_id 得 error chunk；无 keep-alive，长工具可静默数分钟 —— 原生用 URLSession bytes 增量读+空闲超时，断后刷 history 不再弹卡。

### 6. 上传 / 媒体 / 文本辅助
- `POST /api/agents/{id}/upload` multipart file → `{workspace_path,url,filename,media_type}`，turn 以 workspace_path 引用
- `GET /api/agents/{id}/media/preview?source=&mime_type=`；`GET /api/agents/{id}/workspace/download?path=`
- `POST /api/text/assist {kind,text?,context?,locale?}`

### 7. 通知 / 设备工具（session socket）
`WS /api/notifications/ws?token=`：`dashboard_push{agent_id,thread_id,text,agent_name}`、ping/pong。
设备存在（feat/device-tools 分支，未入 upstream 1.0.3b4）：同 socket 多路复用
`device_tools.register{tools[]}` / `device_tool_call{call_id,name,input,thread_id?}` / `device_tool_result{call_id,output?|error?}`，需确认的调用在手机端 park、服务端等 300s。旧版 22 个设备工具：calendar×4、contacts.search、reminders×3、sms×3、phone×2、mail.compose、maps.navigate、location.current、photos.list、health.summary、clipboard×2、notify.schedule、app.open_url。原生重写可直接用 EventKit/Contacts/CoreLocation/HealthKit 等系统框架，权限与同意只在手机端。

### 8. 知识库
- `GET /api/knowledge-bases`、`GET /{kb}`、`GET /capability`（limits.max_document_bytes 预检）、`GET /default-open`（契约未单列）
- 文档：`GET /{kb}/documents?prefix=`（树）、`GET …/{doc}/preview`（服务端解析/OCR、截断 20 万字、给 120s 超时）、chunks/file/content
- 写：建/改/删 base；上传（multipart 字段名 upload）、text 建、rename、delete、reindex；status pending→processing→ready|failed 轮询
- 权限：写需 knowledge_bases 权限+owner/admin，共享库只读 —— UI 直接隐藏写入口
- 引用：tool_result 尾 `<!--octop-kb-citations:[…]-->` 解析为 chip 并隐藏标记

### 9. Cron / 主动关怀
- `GET/POST /api/agents/{id}/cron`（trigger cron:/interval:/date:/agently:；task_type text 默认=原文提醒、agent=真跑 turn、script 不编辑）；`GET/PATCH/DELETE …/cron/{cid}`；`POST …/run-now`；`GET …/runs?page&page_size`（旧服务端 404 隐藏）；`GET /api/cron/settings{timezone}`、`GET …/cron/examples`；无 next-run 字段，只文字描述排期
- `GET/PUT /api/agents/{id}/proactive-care`（403/404/405 隐藏该区）

### 10. 模型 / 偏好 / 设置 / 用量
- `GET /api/providers/resolved` → 可选模型行（旧服务端缺失则隐藏选择器）
- `GET/PATCH /api/preferences`；`GET /api/settings/timezone|upload|hitl|capabilities`
- `GET /api/usage/summary?window&granularity&agent_id`（404=不支持）
- `GET /api/i18n/tools`（工具标签本地化，代码在用）

### 11. 语音
- `GET/PUT /api/voice/active`；`GET /api/voice/providers`
- `POST /api/voice/stt` multipart audio（须 16kHz mono 16bit WAV，MIME 决定解码器）
- `POST /api/voice/tts {text≤8000,provider?,voice_id?,speed?}` → 音频流（契约外、代码在用；tts=browser 时借 edge 预设）
- 实时 `WS /api/voice/stt-stream` 旧版未用；原生可用 Speech 框架做端侧识别

### 12. Agent 浏览器（可选）
`GET /api/browser/env-status`、`GET /api/browser/harness-sessions`、`POST /api/browser/sessions/{id}/handoff`、`WS /api/browser-stream/ws`（~12fps JPEG 帧+输入回传）。需服务端 browser extra，Docker 镜像不带。

## 旧版客户端自有逻辑（非服务端接口）

> **定版（2026-12-29）：主聊-专家分配逻辑明确不复刻。** 主聊调度台、
> 分类专家、分诊派发、路由经验全部不要；完全遵循 Octop 官方逻辑——
> 每个专家自己的线程、用户直接与专家对话，本项目只优化交互和体验。
> 会话列表聚合只是 UI 展示，不是分配。Spaces/设备工具等官方没有的
> 自有逻辑待定，需用户确认，不列入计划。

1. 主聊调度台：入口专家分诊→并行派发到专家/会话→结果回主聊；分类专家、路由经验/纠正、连续性。纯客户端编排，靠多条 chat WS 实现。
2. Spaces 小程序：SDUI 原生包 + HTML 逃生口，空间构建专家交接（docs/spaces-runtime.md）。
3. 本地能力：密码保险库（SecureStore+生物识别+精确域名填充）、本地浏览器、分享收件箱、语音通话、头像状态动画、应用锁、草稿/消息队列、历史缓存。
4. 明确不在旧版范围：admin/用户管理、provider CRUD、IM 渠道、连接器、记忆、workspace 文件、skills CRUD、bridge 链路管理、终端、插件、/api/mobile/*。

## 原生架构建议（待确认）

- SwiftUI + Swift 6 并发；最低 iOS 版本待定（建议 iOS 17 起，Liquid Glass 需 iOS 26 适配层）。
- 分层：OctopAPI（URLSession + Codable 宽容解码）/ ChatSocket（URLSessionWebSocketTask，心跳+重连+探因）/ SessionSocket / Feature 模块 / SwiftData 本地缓存（历史、草稿、名册）。
- 凭据 Keychain；token 滑动续期在 HTTP 层统一拦截。
- Markdown 渲染、代码高亮、表格横滑是旧版已验证的硬骨头，原生需选型（自研 AttributedString vs 第三方）。
- 打包：GitHub Actions macOS runner 出未签名 IPA 自签（沿旧版模式），或 TestFlight（需开发者账号）。
