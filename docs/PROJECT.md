# OctopNative 完整项目文档

> 生成于 2026-12-30，依据 master（`2b4e978`）全量源码阅读。
> 本文是**代码级全景文档**：架构、模块职责、数据流、关键算法、约定与风险点。
> 接口契约见 [API.md](API.md)；接口取舍见 [API-INVENTORY.md](API-INVENTORY.md)；
> 会话体验审计与改造方案见 [AUDIT-2026-12-30.md](AUDIT-2026-12-30.md)；
> 真机回归清单与连接应用探测结论见 [REGRESSION.md](REGRESSION.md)。

---

## 1. 项目定位

Octop 的 iOS 原生客户端（SwiftUI），连接用户**自托管**的 Octop 服务器（契约基线 Octop 1.0.3b4）。从零重写，不复用旧客户端 OctopBot（Expo/RN fork, alpha.84）的代码，只参照其接口契约与产品规格。

核心原则：**完全遵循 Octop 官方逻辑，只优化交互和体验**。每个专家有自己的线程，用户直接与专家对话；不复刻旧版的主聊调度台/分类专家/分诊派发/路由经验。语音通话是唯一确认的例外：通话大脑是通义实时模型（DashScope，用户自备 Key），任务经 function call 转交回当前专家当前线程。

- 零第三方依赖（URLSession / URLSessionWebSocketTask / Keychain / AttributedString Markdown / Speech / AVFoundation / QuickLook / UserNotifications）
- 最低 iOS 17，Swift 5.9+，iPhone/iPad 通用
- Bundle ID `com.hellyw.octopnative`，显示名 **Octop**，URL scheme `octopnative://`
- 工程由 XcodeGen 从 `project.yml` 生成（`.xcodeproj` 与 `App/Info.plist` 不入库）
- CI 出**未签名 IPA**（GitHub Actions macos-15-intel runner），自签安装

## 2. 目录与文件地图

```
App/
  OctopNativeApp.swift          @main 入口；RootView 登录态三态切换 + 双 Tab
Core/                           与 UI 无关或弱相关的核心层
  APIClient.swift               HTTP 客户端（Bearer、滑动续期、错误信封、SSE、multipart）
  AppSession.swift              登录态持有者（restore/login/MFA/logout、通知 socket 生命周期）
  KeychainStore.swift           Keychain 极简封装（token/baseURL/用户缓存/DashScope Key）
  CacheStore.swift              本地缓存层（系统 SQLite3 键值 blob，见 §4.8）
  CrashLogStore.swift           崩溃记录库（MetricKit 诊断 + 异常/信号兜底，见 §4.9）
  Models.swift                  宽容解码模型 + ServerFrame 帧枚举（未知帧降级 .unknown）
  ExtraModels.swift             模型/上传/用量/知识库/Cron/语音/工具开关等模型
  ChatSocket.swift              聊天 WS（心跳、退避重连、重连后 re-subscribe）
  SessionSocket.swift           通知 WS + LocalNotifier + 设备探测复用
  Capabilities.swift            CapabilityStore：按服务器+账号持久化的能力探测状态
  DeviceProbe.swift             DeviceProbeLogic：连接应用探测的纯逻辑（注册/拒绝/在场判定）
  VoiceServices.swift           SpeechDictation（混合听写）+ TTSPlayer（回复朗读）
  VoiceCall/                    语音通话子系统（见 §7）
  SharedViews.swift             Loading/Empty/Error 统一状态组件
  Common/
    Theme.swift                 全部设计令牌（语义色/间距/圆角/动画/字号）
    CommonViews.swift           AvatarView / UnreadBadge / ChatTimeFormatter
    AnimatedAvatarView.swift    AvatarMood + 动态章鱼头像（mp4 循环，Reduce Motion 降级）
    Haptics.swift               触感词汇（light/medium/success/warning）
    NavigationSupport.swift     MinimalBackButton（保留系统返回与边缘滑动手势）
    SocketSupport.swift         SocketReconnectPolicy / WebSocketURL / JSON 宽容访问器
    ChannelProbeField.swift     通道地址探测输入行（登录页/设置页共用）
Core/
  ServerProfile.swift           通道模型 + 选路/归类纯逻辑（ServerProfileLogic）
  ChannelMonitor.swift          选路引擎（NWPathMonitor + 并行探测 + 防抖/冷却/失败计数）
Features/
  Auth/LoginView.swift          登录流（双地址探测→账号密码→MFA）
  Agents/ConversationsView.swift  会话列表（专家聚合）
  Agents/AgentDetailView.swift  专家详情（状态/启停重载/工具开关）
  Chat/ThreadDrawer.swift  聊天页右侧线程抽屉（切换/新建）+ 长按新会话环 + 快捷指令模板
  Threads/ThreadListView.swift  历史线程 sheet（已被抽屉取代，暂留备用）
  Chat/                         聊天页（见 §5）
  Settings/                     设置全家桶（账号/知识库/Cron/用量/语音/通话/连接应用/服务器通道）
  VoiceCall/VoiceCallView.swift 通话全屏页
Tests/OctopNativeTests.swift    ~40 个测试用例（纯逻辑单测，见 §9）
scripts/decode-assets.sh        CI 中把 base64 资产还原为二进制（图标/吉祥物/6 个头像 mp4）
docs/                           API 契约、清单、审计、本文
project.yml                     XcodeGen 工程定义
.github/workflows/build.yml     CI：测试（非阻断）→ 构建 → 打 IPA → Release
```

资源：`App/Assets.xcassets`（AppIcon 1024 单尺寸、LaunchMascot、LaunchBackground 浅/深色、LaunchWordmark 及深色变体——均以 `.b64` 文本入库，CI 解码）；`App/Resources/Avatar/octopus-{idle,routing,executing,waiting,done,error}.mp4`（六状态短片，约 172K）。

## 3. 分层与数据流总览

严格三层：**API 层（APIClient + 两个 Socket）→ 状态层（AppSession / 各 ViewModel/Engine）→ 视图层（Features）**。页面永不直接发请求。

```
AppSession (@MainActor, ObservableObject, environmentObject)
 ├─ api: APIClient?            ── 所有 HTTP（baseURL 跟随当前通道）
 ├─ sessionSocket: SessionSocket? ─ 通知 WS（全局唯一）
 ├─ capabilities: CapabilityStore ─ 能力灰度状态
 ├─ channelMonitor: ChannelMonitor ─ 双通道探测与选路（见 §4.10）
 └─ state/user/profile/currentChannel/channelEpoch/unreadRefreshToken

ChatViewModel (每线程一个)
 ├─ socket: ChatSocket (每专家一个) ─ frames: AsyncStream<ServerFrame>
 ├─ frameTask: Task 消费 frames → handle(frame)
 ├─ messages: [DisplayMessage] ── 唯一展示事实源
 └─ queuedTurns / sentPayloads / answeredHitlIds …

VoiceCallEngine (每通电话一个)
 ├─ client: RealtimeClient (DashScope WS，音频线程直发)
 ├─ audio: CallAudioEngine (16k 上行 / 24k 下行 / 回声消除)
 └─ taskSocket: ChatSocket (转交任务用，复用同一专家线程)
```

关键跨层数据流：

1. **启动**：`AppSession.init → restore()`：Keychain 取 baseURL+token → `GET /api/auth/me` 校验。仅 401 / 403 USER_DISABLED 登出；网络错误/5xx 保留会话（用缓存 profile）。
2. **进入聊天页**：`ChatViewModel.start()` → connectSocket → 拉模型目录（异步）→ `loadHistory()`（offset=0，处理 history_loading 轮询）→ `subscribe(thread_id)` → markRead。
3. **发送**：空闲 `deliver()`（乐观上屏 + WS `user_turn`，`client_pending_id` = 本地消息 ID）；忙时 `enqueue()` 本地队列，busy→false 时 `drainQueue()` 逐条发。
4. **接收**：ChatSocket.frames AsyncStream → `handle(frame)`；token/reasoning 50ms 合并发布；非流式帧先 flush 缓冲保序。
5. **通知**：SessionSocket 收 `dashboard_push` → 前台 `unreadRefreshToken += 1`（会话列表刷新），后台 `LocalNotifier.post`。
6. **token 滑动续期**：APIClient.handleRenewal 拦截所有响应的 `X-Octop-Access-Token` → onTokenRenewed 回调 → Keychain 持久化。

## 4. 核心模块详解

### 4.1 APIClient（App/Core/APIClient.swift，469 行）

- `@MainActor final class`，30s 请求 / 120s 资源超时。
- **normalizeBaseURL**（nonisolated，可测）：补 `https://`、去尾斜杠/query/fragment、host 小写；拒绝无 host 与非 http(s)。支持子路径前缀（`http://nas.local:8080/octop/`）。
- **agentPath / encodeComponent / threadPath**：bridge id `bridge:conn1:main` 中的 `:` 需 percent-encode；threadPath 是所有线程级调用共享的路径形状。
- **APIError**：三形态解析——Octop 信封 `{error:{code,message}}`、FastAPI 裸 `{detail}`、`{setup_required:true}`；`isUnauthorized`/`isUserDisabled`/`isMissingEndpoint`(404/405 = 旧服务端判定键)。
- **uploadMultipart**：手写 multipart（chat 用字段 `file`、知识库用 `upload`），180s 超时。
- **downloadData**：Bearer 头鉴权下载（绝不放 URL）；`absoluteURL`（仅媒体直载场景）才附 `?access_token=`。
- **hitlResumeStream**：`POST …/chat/hitl/resume` SSE 增量读——`bytes.lines` 逐行、按空行分组 `data:` 行、每事件解码为一个 ServerFrame yield；无 keep-alive 注释，靠资源超时兜底；终止时取消 Task。

### 4.2 ServerFrame 帧模型（Models.swift，895 行）

`enum ServerFrame`：**解码永不失败**——`JSONSerialization` → 字典 → 按 `type` switch，未知类型 → `.unknown(type)`，非 JSON → `.unknown("")`。覆盖帧：token / reasoning / tool_call_chunk（args 为 partial-JSON 增量字符串）/ tool_result（**双形态**：harness `messages[]` 列表与扁平 `{name,id,output}`）/ hitl_required / done / error / turn.started / turn.resumed / turn.ended / thread_title / attachment（url 取 `url` 兜底 `preview_url`）/ user / turn_status / dashboard_push / device_tool_call / pong / unknown。

`extractText`：从 string / content-block 列表 / dict / NSNumber 中榨出可读文本，兼容 harness 转发的各种 content 形态。

**宽容解码体系**（全项目贯穿的硬约定）：
- `FlexibleDecode.string/int/bool/date`：类型错位时跨类型降级（Int→String、String→Int、0/1→Bool）。
- `FlexibleDecode.date`：epoch 秒/毫秒（>1e10 判毫秒）双兼容 + ISO-8601 字符串；`0` = 从未 → nil。
- `JSONValue`：递归 JSON 树 enum，`displayText` 供工具卡渲染。
- `ContentBlock`：text / thinking / tool_use / tool_result / file(image|file|video|audio) / unknown。
- `HistoryPage.hitlPending`：旧服务端发裸 boolean → 无 pending_id 无可应答 → 解码为 nil。
- `ToolSettings`：三种形态（`{tools:[{name,enabled}]}` / `{name:bool}` / `{settings:{…}}`）读入并**按原形态写回**。

### 4.3 ChatSocket（303 行）

- `WS /api/agents/{id}/chat/ws?token=`；25s 应用层 ping（服务端不发心跳）。**75s 半开看门狗**（`SocketReconnectPolicy.isSilent`）：25s 心跳发出时若距最后一帧 ≥75s（≈3 个心跳无回音）→ 判定死链（NAT 失效/服务端消失时 send 仍能写进内核缓冲）→ teardownBroken 拆链重连；流式轮次持续刷新 lastInboundAt 不会误伤。
- 指数退避重连：1/2/4/8/16、封顶 30s（`SocketReconnectPolicy`，与 SessionSocket 共用）。
- **连接状态机** `ChatConnectionState`：disconnected/connecting/connected/reconnecting/failed。连接成功以**收到第一帧**为准（握手被拒常表现为无码 1006，代码注释明确此契约）。
- `sendJSON` 返回 Bool：无 socket 同步返回 false；**异步发送失败会主动拆掉 socket 并启动重连**（而非静默丢帧）。
- `sendUserTurn`：附件**必须嵌 `messages[].content`**（顶层 `attachments` 字段被服务端 Pydantic 丢弃）；图片块带 `source{type:url,url,media_type}` + `workspace_path` + `preview_url`；重连后自动 re-subscribe（`subscribedThreadId` 记忆），re-subscribe 的 `turn_status` 回复校准 UI。
- `onReconnect` 回调（仅在**非首次**连上时触发）→ ChatViewModel.resyncAfterReconnect 刷历史。

### 4.4 SessionSocket + LocalNotifier（242 行）

- `WS /api/notifications/ws?token=`，登录期间全局一条。同样心跳/退避 + 75s 半开看门狗；ping/JSON 统一走一个 send 路径，**异步发送失败按 task 身份守卫触发 teardownBroken 重连**（不再吞错）。
- `dashboard_push` → `onDashboardPush`（agentId, threadId, text, agentName）。
- **设备探测复用**（ConnectAppsProbeView）：`startDeviceProbe/stopDeviceProbe` 发 `device_tools.register`（注册一个无害的 `clipboard.read`，`requires_confirmation:true`）；收到 `device_tool_call` 即证明服务端支持设备在场 → **永远拒绝执行**（回 refusalPayload）并记录 → `onDevicePresence` → `capabilities.mark(.connectApps, .supported)`。探测仅在该页打开期间注册，不常驻。
- LocalNotifier：后台 push 时发本地通知；前台只刷列表。

### 4.5 CapabilityStore（Capabilities.swift）

按 `server + username` 为 key 持久化（UserDefaults）六项能力判定（connectApps / knowledge / cron / voice / usage / modelPicker）。server 键在双通道改造后为 **profile.id（UUID 字符串）**——同一实例换通道（内网/外网地址互换）不重探；旧 URL 键成孤儿、首次全重探（允许）。状态机：unknown → probing → supported | unsupported。**404/405 = 证明不支持**（灰显 + "请升级服务端"文案）；网络错误不算证据。`unknown` 与 `unsupported` 都灰显但文案不同（不把未证明当成已证明不支持）。换服务器换账号从零重探。

### 4.6 KeychainStore（59 行）

`kSecClassGenericPassword`，service `com.hellyw.octopnative`，`kSecAttrAccessibleAfterFirstUnlock`。六把钥匙：accessToken / baseURL / username / cachedUser / dashscopeKey / callEndpoint。登出仅清 token+cachedUser（baseURL/username 留作登录预填）。**代码零硬编码服务器地址与凭据**。

### 4.7 AppSession（313 行）

- State：restoring / signedOut / signedIn；RootView 按此切换（动画 + scenePhase → isForeground）。
- 登录流：登录页 serverStep 先双地址并行探测选路（见 §4.10）→ `checkServer`（`/api/health` 判 setup_required，拉回 captcha 配置）→ `login(profile:channel:username:password:captchaToken:)`（MFA 则暂存 pendingProfile/pendingChannel 返回挑战）→ `verifyMfa` → `completeLogin`（`consolidateProfile` 合并 draft 与已有 profile（任一通道地址交集命中→沿用原 id/mode，缓存 scope 不劈叉）→ 写 profile + Keychain、建 client、enterSignedInState）。LoginView 每步互斥提交（isBusy）；验证码 token 输入框在账号步；MFA 步可返回重新登录；更换服务器会清空密码/验证码/MFA 上下文（保留地址与探测结果）。
- `makeClient` 挂 onTokenRenewed，**带身份守卫（self.api === client 才写 Keychain）**——被替换的旧 client 续期不得覆盖新账号的 token。同样挂 `onTransportResult`（身份守卫喂 channelMonitor，见 §4.10）。
- `unreadRefreshToken`：每次 dashboard_push / 本地标已读 bump，会话列表 onChange 重载。
- **通道切换传播**：`channelEpoch` 每次 `switchChannel` +1（同通道重连也通知）→ ChatView onChange 触发 `handleChannelSwitch`（重建 socket + re-subscribe + loadHistory merge 校准）、ConversationsView onChange 重拉列表。
- 登出（logout / handleUnauthorized 共用 async clearCredentials）：停通知、`channelMonitor.stop()`、清 token+cachedUser、断开 client 引用，然后 `await 离场 cache.invalidate()`——原子清空本账号 scope 并把 actor 封为已失效，登出前捕获的旧写入全部被拒；**其他账号的 scope 行不动**。profile 属服务器配置非账号，登出保留。

### 4.8 CacheStore（App/Core/CacheStore.swift，本地缓存层，v2）

- **系统 SQLite3**（`import SQLite3` + libsqlite3.tbd，零第三方依赖）：表 `cache_v2(scope TEXT, key TEXT, payload BLOB, PRIMARY KEY(scope,key))` WITHOUT ROWID，WAL + busy_timeout 2s；DB 在 Application Support/OctopCache.sqlite3（测试注入临时路径）。
- **每次登录一个 actor**（`AppSession.enterSignedInState` 构造，`private(set) var cache`）：网络任务在起點捕获该实例，登录切换后旧任务仍持有离场 actor——它不会写进新账号，而 `invalidate()` 使离场 actor 原子清空并拒绝后续读写（actor 内同步执行，删除与封禁之间无 await 间隙）。scope = `CacheKey.scope(server: profile.id.uuidString, userID:稳定id, username 兜底)`——双通道改造后 server 键为 **profile.id** 而非 URL：同一实例内网/外网地址互换不劈叉缓存；旧 URL 键数据自然不可见（沿 v1→v2 遗弃先例）。
- **键组件 Base64 编码**：agentId/threadId 里的点是数据不是分隔符，`("a.b","c")` 与 `("a","b.c")` 不可能同键。条目：`agents.mine`；`threads.{agent}`；`history.{agent}.{thread}`=最新一页历史（limit 50）；`preview.{agent}.{thread}`=行预览页（limit 5，history_loading 中的空页不缓存）。
- **存服务端原始 JSON bytes 而非解码后模型**：读缓存走与网络完全相同的 JSONDecoder 管线，服务端契约变化时缓存只解码失败被忽略（`try?` 全兜底），绝不被误读。
- **写守卫**：所有 save 前查 `Task.isCancelled`（视图 .task 取消→登出拆视图→在途请求的写被丢弃）；actor 失效后 save 返回 false；零长度 BLOB 用 `sqlite3_bind_zeroblob` 写、按命中返回 `Data()`（sqlite3_column_blob 对空 blob 返回 NULL，用列类型区分 miss）。
- **失败安全**：DB 打不开自动降级为该 actor 进程内字典；`prepare/bind/step` 返回码全部检查，OSLog 只记操作名+SQLite 错误码，**绝不打印服务器/账号/键/内容**。Settings 的"清除缓存"只清当前账号 scope，失败有错误提示、不假报成功。
- API：`save(key:data:)` / `load(key:)` / `remove(_:)` / `removePrefix(_:)`（substr 精确前缀比较——LIKE 会误删 `Alice`/`alice.dev` 这类同形账号，已弃用）/ `removeAll()`（仅本 scope）/ `invalidate()` / `totalBytes()`。
- 兼容说明：v1 的 `cache` 表（host|username 旧作用域，无法安全映射到新身份）**保留在磁盘但不再读取**——逻辑上不可见，未物理删除，不做静默迁移。
- 消费方：ChatViewModel（历史页冷开秒显 + fetchThreads 缓存）、ChatView 抽屉（cachedThreads 预填）、ConversationsView（agents/threads/preview 三级缓存回退，离线渲染整页列表）、SettingsView（本地缓存行显示体积+清除）、AppSession（登出 invalidate 离场实例）。
- 测试：Tests/CacheStoreTests.swift（roundtrip/覆盖/前缀删除含大小写与通配符字面量/同库多账号精确隔离+离场失效+迟到写拒绝/键组件不可重叠/scope 完整区分 scheme+port+路径+账号/空 BLOB/降级/字节数）。

### 4.9 CrashLogStore（App/Core/CrashLogStore.swift，崩溃记录库）

- **零第三方依赖的三层采集**：① MetricKit——`MXMetricManagerSubscriber` 收 `MXDiagnosticPayload`（崩溃/卡顿诊断），`jsonRepresentation()` 原文落盘；标准指标不收集。② NSException——`NSSetUncaughtExceptionHandler` 当场写完整记录（name/reason/callStackSymbols）。③ 致命信号兜底——SIGABRT/SEGV/BUS/ILL/FPE/TRAP（Swift trap 多为 SIGTRAP），安装期预生成 JSON 模板并预开文件描述符，处理器内**只做一次 `write` 后恢复默认处置重抛**（iOS 仍生成系统 .ips），绝不在信号上下文分配内存。
- **存储**：Application Support/OctopCrash/*.json；信号崩溃经 `signal-crash.pending` 滚动——下次启动检测到非空 pending 则按文件 mtime 重命名为 `signal-<epoch>.json`（崩溃时刻 = 文件 mtime），随后重建空 pending 供本次会话。MX 按天批量送达；**未签名侧载环境 MetricKit 是否送达需真机验证**（REGRESSION §9）。
- **解析宽容**：kind 由 JSON 正文判定（`type=signal/exception`、`crashDiagnostics`/`hangDiagnostics` 非空），垃圾数据回退文件名前缀；文件名内嵌 epoch 供排序。记录上限 60 自动淘汰最旧。
- **导出**：全部记录按时间正序合并为单个 JSONL 临时文件走系统分享面板（设置 → 崩溃日志 → 导出）；清空带确认。数据仅存本机，不上传。
- 接入：`OctopNativeApp.init` 调 `CrashLogVault.bootstrap()`（幂等）；`MXMetricManager` 对订阅者持弱引用，订阅者由枚举静态持有。测试：CrashRecordKindTests（种类解析/垃圾回退/文件名 epoch）。

### 4.10 双通道（ServerProfile + ChannelMonitor，内网/外网自动选路）

同一 Octop 实例有内网（局域网地址）与外网（DDNS/Tailscale）两个入口，token 通用。一次登录、自动选路、无感切换；服务端零改动。

- **ServerProfile**（App/Core/ServerProfile.swift）：单 Profile（结构预留多配置），id/name/intranetURL/extranetURL/mode(auto|intranet|extranet)。地址一律存 normalize 后字符串；持久化 UserDefaults `server.profile.v1`（非凭据）。Keychain .baseURL 继续双写（登录页预填与兜底），profile 为唯一事实源。
- **guessChannel(host:) 纯函数**（F19）：私有 IPv4 段（10/8、172.16-31、192.168/16、100.64-127 CGNAT、127/8）、`.local` 后缀、无点裸主机名、IPv6 回环与 ULA（fc/fd 前缀）→ 内网；其余 → 外网。
- **ChannelMonitor**（App/Core/ChannelMonitor.swift）：NWPathMonitor 变化 → 防抖 1s → 并行探测全部已配置通道（匿名 `GET /api/health` 3s 超时不带 token；拿到 HTTP 响应即算可达，`SETUP_REQUIRED` = 可达但未初始化，≥400/解码失败同样证明链路通）。探测结果只存内存。OSLog 只记通道类型+错误码，绝不记地址（§6.4）。
- **route 纯函数**：auto 模式内网通→内网、内网不通外网通→外网、**全不通→nil（保持当前连接离线渲染）**；锁定模式无视探测返回锁定通道（F11 不偷偷走外网），探测失败另发 `onChannelUnavailable`（提示 + 设置页一键切回自动）；目标 == current 返回 nil 不重连。
- **失败触发重探测**（F16）：APIClient `onTransportResult` 连续 2 次网络层失败（任何一次拿到 HTTP 响应即清零）或 ChatSocket `onReconnectFailure` 3 次失败 → probeNow；探测完成清零双计数。
- **切换执行**（AppSession.switchChannel）：换 APIClient baseURL → 重建 SessionSocket + capabilities → `channelEpoch += 1` → 视图 onChange 传播；自动切换顶部中性胶囊提示 2s（§10.2 开关可关）。自动决策带 **10s 冷却**（F12，manual 绕过）。
- **ChatViewModel.handleChannelSwitch**：cancel frameTask（防双帧循环）→ 断旧 socket → 重绑 api/cache → connectSocket + re-subscribe + `loadHistory`（复用 resyncAfterReconnect 的 merge 语义，不重发 user_turn、QueueGate 照常扣住，F15）。
- **隔离键**：CacheStore scope 与 CapabilityStore 键的 server 段均为 profile.id——同实例换通道缓存/能力不重置；旧 URL 键遗弃不迁移。
- **迁移**（F7）：老版本单 baseURL（Keychain）→ 首启 `migrating` 按 guessChannel 归类入对应字段、id=UUID 持久化，不重新登录；restore 同时用 Keychain 上次地址做**保底直连**（两通道全不通时 route 返回 nil，不能卡 restoring），探测异步后补。
- **明文提示**（F6）：登录页/设置页外网 http 保存前 confirmationDialog 确认一次。
- 测试：ServerProfileLogicTests（route/guessChannel/明文/migrating/持久化）、ChannelMonitorTests（失败计数/冷却/锁定失败上报，注入 probe+短阈值）、CacheScopeIsolationTests（scope 同 id 隔离、不含 URL 片段）。

## 5. 聊天子系统（Features/Chat/，约 3300 行）

### 5.1 ChatViewModel（1504 行，最复杂的类）

**状态发布**（全部 private(set)）：messages / isBusy（didSet false→drainQueue）/ queuedCount / isLoadingHistory / hasMoreHistory / pendingHitl / isAnsweringHitl / errorMessage / threadTitle / pendingAttachments / modelCatalog(+Loaded) / selectedModelRef / conversationMode / reasoningMode / isSocketConnected / connectionState / isCancelling / cancelUnconfirmed / forceUnlocked / isStalled / transientMood。

**发送生命周期**：
- `send` →（canSend）`deliver` 或 `enqueue`。`deliver`：乐观上屏（sendState=.sending）→ `pendingEcho = PendingUserEcho(localID, text)` 记录 → isBusy=true → `sendUserTurn(clientPendingId: 本地消息ID)`；返回 false → markSendFailed。
- **echo 匹配（PendingUserEcho）**：`handle(.user)` 先比对——显式 `client_pending_id`（帧新增可选字段，宽容解码）优先于本地 ID；无 ID 的旧服务端仅允许**首尾空白规范化后完全同文**匹配，截断/其他设备的消息绝不会被误吞。命中后本地气泡**改用服务端 message_id**（后续历史页同行不再重复出气泡），置 .sent；未命中且带 message_id 的按 id 去重后作为 echo 气泡追加。`turnStarted/turnResumed` 兜底 markPendingEchoSent（echo 匹配窗口保持到 turn.ended/turn_status inactive 才关闭）。
- **重发**：`resend` 由 canSend + sendFailed 双守卫（双击防重复提交），复用同一 client_pending_id。
- **本地队列**：忙时/HITL 待答时输入进 `queuedTurns`，busy→false 逐条 drain；长按可 cancelQueued。队列属当前线程，不持久化。

**流式渲染**：
- token/reasoning 进 `pendingTextBuffer/pendingReasoningBuffer`，**50ms 合并发布**（首块立即、任何非流式帧前同步 flush——保序与内容完全一致）。
- tool_call_chunk 按 `chunk-{index}` 累积 argsText；tool_result 按 id/名称/唯一未完成工具回填。
- hitl_required → pendingHitl + finishStreaming（保持 busy）；done 仅 hitlPaused 时结束流式，**不释放 busy**（done≠turn.ended 契约）；turn.ended → confirmIdleFromServer + finishStreaming + 瞬态表情 + markRead + 刷最新页（仅当未深翻页 nextOffset<=50）；turn_status active/inactive 校准 busy。
- error → turnHadError + 流式气泡挂 errorText + 空回复时回滚最后一条用户消息为 sendFailed。
- **迟到帧防护（streamClosed）**：turn.ended 或 turn_status inactive 即封流——之后同线程迟到的 token/reasoning 不再置忙、不再动 messages；新一轮 turn.started/turn.resumed/turn_status active 解封。旧版服务器无启动帧直接发 token 的首条流照常工作。thread 隔离：`isForThisThread` 过滤（**无 thread_id 的帧放行**——契约如此）。

**历史分页**：
- offset 语义：每存储行计数（含 tool 行），下一页 `offset + limit`，绝不 `offset + messages.count`；stableID（id 优先，否则 role|时间戳|文本前缀）去重跨页重叠。
- `history_loading`：按 hint（钳 0.5–5s）轮询最多 20 次（~30s），超时报错可重试——**绝不显示成空会话**。
- `applyNewestPage` → `mergeNewest(history:local:keepStreaming:)`：**合并而非整表替换**——排队/失败/发送中本地气泡与流式气泡（turn 活跃时）全部保留；已发送本地用户气泡按"同文本无附件"逐个对消（同文连发不误吞）。纯函数，单测覆盖。
- `displayMessages(from:)`：历史行→气泡；tool 行折叠进前一 assistant 气泡；纯 tool 脚手架空行跳过。

**停止升级梯（CancelEscalation，纯逻辑）**：按 stop 立即 WS+HTTP 双发 cancel → 3s 未确认 re-subscribe+刷历史 → 8s 重发双 cancel → 15s 放弃，进入 `cancelUnconfirmed`（重试 / 本地 forceUnlock）。forceUnlock：清 busy/cancelling 但 `forceUnlocked=true` 扣住队列（QueueGate：防向可能仍在执行的服务端 turn 二次提交），由用户显式确认或服务端证空闲（turn_status inactive/turn.ended）释放。

**看门狗（TurnWatchdog）**：busy 且无 HITL 且 120s 无任何帧 → isStalled 横幅（只呈现，绝不宣告 turn 结束、绝不自动重发）。

**模型与模式**：`GET /api/providers/resolved`（404 → modelCatalog=nil → 灰显选择器）；选择即 `PATCH …/threads/{tid}` 持久化（model_ref/conversation_mode/reasoning_mode），并随每轮 user_turn 发送；bridge: 前缀与 managed kind 的专家不显示选择器。

**HITL**：`answerHitl` 先清卡 + isAnsweringHitl + `answeredHitlIds.insert(pendingId)`（历史恢复同一 pending_id 永不再答）→ SSE resume 帧回灌同一 handle；断流 → 刷历史而非重弹卡。

### 5.2 ChatState.swift（187 行，纯逻辑）

ChatConnectionState / ChatTurnState.derive（优先级：HITL 等待 > 取消中 > 忙（有内容=running 无=starting）> 失败/idle）/ MessageSendState / DraftStore.key（`draft.{agentId}.{threadId}`）/ ChatScrollPolicy（前置历史绝不拽底；近底或末条是自己才跟随）/ ToolArgsFormatter（仅完整可解析 JSON 才美化，否则原文标注生成中）/ CancelEscalation / TurnWatchdog / QueueGate。**全部 nonisolated 纯函数，可脱离 socket 单测。**

### 5.3 ChatView（1858 行）

- 页面结构：messageList + HitlCard + 各横幅（重连 / cancelUnconfirmed / forceUnlocked / stalled）+ 待发附件条 + composer（空草稿时上方显示快捷指令 chips：新对话 / 压缩上下文 / 继续 / 总结对话——点按填入草稿并聚焦，纯客户端模板，走普通 `user_turn`）。
- **自定义聊天头部**（Muse 式，系统导航栏整体隐藏）：左返回 chevron、中间上下结构（AnimatedAvatarView 40 + ChatStatusLine 彩点+状态文案）**可点**、右电话。次要入口收进中间身份的 Menu：历史对话（开抽屉）/ 专家详情 / 模型与模式——不再额外加按钮，无偏移出屏的图标。
- `viewModel.statusText`：与 avatarMood 同优先级的纯文字状态（等待确认 / 重连中 / 正在执行 X / 排队 N 条 / 长时间无响应 / 已本地解锁 / 已完成 / 出错了 / 空闲）。
- **Composer（微信式）**：灰底胶囊输入框，左 + 附件、右麦克风、忙时停止、发送。**长按输入框按住说话**：`onLongPressGesture` 触发 `dictation.beginHold`，`onPressingChanged(false)`（松手）触发 `endHold`——松开即结束并转写；启动期（权限/路由请求）就松手会取消未成形的录音（SpeechDictation.holdRequested）；录音中点波形取消并恢复原草稿；轻点仍聚焦键盘；麦克风按钮保留点击切换的显性入口。
- **手势**（一个 `DragGesture(minimumDistance: 0)` simultaneous 于消息列表，阈值常量在 ChatGestures）：左滑 >56pt（水平主导、起点 x>24 避让系统边缘返回）→ ThreadDrawer 右侧抽屉；按住不动 ≥0.6s（晚于系统 context menu 触发，长按消息不会闪环）出现 NewChatHoldRing，环满 1.3s 即时创建新会话（位移 >10pt 取消；onChanged 完成时触发 + onEnded 兜底静止手指）；键盘弹出时下拉 >32pt → 收键盘并滚到底；底部上拉两段式刷新（PullRefreshPhase：hinting"继续上拉确认刷新，松开取消"→ 48pt armed"松开立即刷新"→ 松手触发 `syncHistory`；拉回阈值以下再松手 → "已取消刷新"提示 1.2s，进度环以 48pt 拉满为 100%）。`.scrollDismissesKeyboard(.immediately)`。
- **ThreadDrawer**（右滑关闭，阈值 120pt 或速度 >700）：列当前专家线程（新建对话行置顶、当前线程高亮）、点选切换（`.id` 重建）；打开时 `.task(id:)` 拉取线程（viewModel.fetchThreads）。
- 新会话入口三处：抽屉"新建对话"、快捷 chip、长按环——统一 `viewModel.createThread()`（POST threads）→ `selectThread` 切换。
- `.id(thread.threadId)` 切线程整页重建（草稿从 UserDefaults 恢复）；`.toolbar(.hidden, for: .tabBar)` push 后藏 TabBar。
- 智能滚动：isNearBottom/hasNewBelow + 回到底部按钮；草稿 onChange 即存；scenePhase active → resync（内部走 syncHistory）；dictation.transcript 变化按 DictationLogic.joinDraft 并入草稿；空消息且加载中 → LoadingStateView。
- **历史缓存**：fetchHistory 走 requestData 拿原始字节，最新一页成功即写本次登录的 cache actor（Task 已取消则跳过；actor 失效后写被拒）；loadHistory 冷开（messages 为空）先渲染缓存页（turnActive/HITL 强制忽略——只有实时响应可置忙/挂确认），网络成功后照常合并覆盖；**网络失败且屏幕上是缓存内容时，缓存的分页状态不可信（线程可能已增长使偏移漂移）→ 隐藏"查看更早"**，下次成功刷新恢复。解码失败即静默忽略。抽屉打开时 cachedThreads 先填列表再刷新。
- Markdown 块级渲染（MarkdownText.swift）：自研行解析器 → heading/paragraph/list/quote/table/code/rule 六块；块内 inline 用 `AttributedString(markdown:)`；代码块有复制按钮；**流式不完整降级**：未闭合围栏渲染为代码卡、残缺表格保持段落。
- **内联解析缓存**（MarkdownParseCache）：`attributed(_:)` 是全部 5 处内联解析的唯一漏斗，NSCache 键 = 源文本（NSString 等值比较）；<64B 不缓存（流式增长尾段每次 flush 都是新文本，短输入解析本就便宜）；上限 4096 条 / 4MB + 系统内存压力自动淘汰；命中/未命中计数供基准与测试；颜色与字体不烘进缓存值，跨浅深色复用安全。

### 5.4 附件（AttachmentView，385 行）

- 选择即上传（PhotosPicker / fileImporter）→ PendingAttachment 状态机 uploading/ready/failed（chip 可移除/重试）。
- **上传大小预检**：进线程时 `GET /api/settings/upload` 拉 `max_upload_mb`（4s 超时，失败静默 → fail-open 不拦截，超限由服务端兜底拒绝）；判定纯函数 `ChatViewModel.uploadRejectionMessage` 两处共用——fileImporter 在**读入内存前**按资源大小拒选（大文件不落地内存）、addAttachment 入队前按 data.count 兜底；恰等限制放行，仅 > 拒绝。
- 图片：Bearer 头经 `media/preview?source=` 加载；点开全屏 viewer（捏合/双击/下滑关闭）。本地刚选的图先显示 localData 免下载。
- 非图片（含视频/音频/SVG）：经 `workspace/download?path=` 下载到临时文件 → QuickLook 打开。

### 5.5 HITL 卡（HitlCardView，210 行）

问答卡（ask_user_question：选项单选/多选/自由文本，respond 决策 message ≤8000 截断）与审批卡（approve/reject 按 allowed_decisions 显示）；决策数必须等于 action_requests 数。

## 6. 会话列表与线程

- **ConversationsView**：每行=专家+其线程聚合（最近活跃线程的预览/时间、未读总数、任一线程置顶则行置顶 pinnedThreadIds）。搜索本地过滤（专家名/线程标题）；下拉刷新；unreadRefreshToken onChange 重载；行重排用动画（identity=专家）。点行 → `open`：最近线程（无线程则 POST 新建）→ ChatRoute push。左滑标已读 / 长按看详情。**缓存优先**：loadFromCache 用本次登录 cache actor 的 agents.mine + threads/preview 缓存离线渲染整页（api==nil 全走缓存、无网络调用），网络成功后覆盖（回写 UI 前查 Task.isCancelled + session.api 身份）；线程/预览拉取失败各自回退缓存而非降级成空行；有缓存时加载不显示全屏 spinner。**专家聚合并发窗口 3**（自托管服务器弱网下突发请求会超时；group 结果循环中遇取消即 break，scope 退出自动取消子任务）；预览 history_loading 中的空页绝不写缓存。
- **ThreadListView**（200 行）：聊天页历史线程 sheet（pinned→新近，切换/新建/置顶/删除，409 提示流式中不可删）。**已被 Chat 的右侧 ThreadDrawer 取代，当前无调用方，暂留备用。**
- **其他页面手势**（swipeActions）：定时任务行 leading=立即运行/启停（allowsFullSwipe:false）、trailing=删除，contextMenu 同步启停；知识库文档 leading=重新索引、trailing=删除（canWrite），contextMenu 补删除；专家详情工具开关行 trailing=启用/停用（复用 toggleBinding 乐观更新+失败回滚）；设置页退出登录 trailing=退出（确认弹窗保留）、服务器地址 leading=复制地址（contextMenu 同步）。
- **AgentDetailView**（282 行）：状态（state/lastError/渠道/cron 计数）、start/stop/reload（204）、tool-settings 开关（GET 形态感知 PUT 同形态写回）。

## 7. 语音子系统

### 7.1 听写与朗读（VoiceServices.swift，684 行）

- **DictationLogic**（纯逻辑）：路由（browser/空=端侧；none/disabled=禁用；其他=云端）；`mergeSegments` 长听写分段拼接——新段常重听旧段尾部，按最长后缀/前缀重叠去重（CJK 直接拼接、ASCII 词间补空格）；joinDraft。
- **SpeechDictation**：混合路由（先按缓存 provider 开麦即录，后台刷新下次生效；**同服务器首用只发一次 `/api/voice/active`**，旧实现会并发两个相同请求）；**按住说话**（`beginHold`/`endHold`，ChatView 长按输入框触发）：启动期（麦克风权限、路由请求）就松手经 `holdRequested` 取消未成形的录音，绝不"松手后才开始录"；`toggle` 仍是麦克风按钮的点击切换入口。云端 m4a 16k mono 录音 → multipart `audio` 上传 `POST /api/voice/stt`，**云端失败回退端侧识别同一段录音**（不丢话语）。端侧：SFSpeechRecognizer(zh-CN) + 分段轮转（50s 段限防 1 分钟识别上限）+ 静默 4s 自动结束（保留文字）+ 无声 7s 报错；hotwords/标点/partial 结果；音量波形（RMS → −50..0 dB 提升曲线）。
- **TTSPlayer**：`POST /api/voice/tts`（text ≤8000）；active.tts=browser 时借 edge 预设；AVAudioPlayer 轮询自然结束；stop 即取消任务。

### 7.2 语音通话（VoiceCall/ 五文件 + VoiceCallView，约 2900 行）

**架构**：手机经 DashScope Realtime WS 直连通义千问实时模型（`qwen-audio-3.1-realtime-flash` 默认），用户自备 Key（Keychain，仅尾 4 位提示）；**不经 Octop 服务器**。真实任务经 function call（run_bot_task / cancel_bot_task / confirm_bot_task）转交回当前专家当前线程（一次一件，独立 ChatSocket + SSE HITL resume），步骤/确认/结果回通话播报（系统注记 conversation.item.create），完整内容在聊天里。

- **RealtimeClient**（394 行）：DashScope 事件协议（session.update → session.updated 握手 10s 超时 / input_audio_buffer.append 上行 / response.audio.delta 下行 / 转写事件 / function_call / error）。`sendAudio` 从**音频线程**直发（NSLock 保护 task/isReady，不跳 MainActor 保延迟）；握手拒绝读 HTTP status 映射错误（401/403→keyInvalid、402→欠费、429→busy…）；`response_idle_timeout` 判定为静默关闭（重连不报错）。`sessionConfig`：smart_turn_v2 VAD、内建转写、联网搜索开、任务工具按需注入；saver 模式 modalities 仅 text + max_history_turns 8（省钱：文字回复本机逐句朗读）。
- **CallAudioEngine**（623 行）：16k PCM16LE 上行（任意源重采样 AVAudioConverter + 单声道映射 + PCMFramer 40ms 切帧 + MicGate 灵敏度门限）/ 24k PCM16 下行播放（AVAudioEngine + AVAudioPlayerNode + 回声消除 .playAndRecord voiceChat）/ 系统语音 TTS 通道（saver 模式）/ 中断与路由回调。**RealtimeClientBox**：锁保护盒让音频线程无跳主 actor 拿到当前 client。
- **VoiceCallEngine**（938 行）：CallPhase（connecting/live/reconnecting/ended）× CallTalkState（listening/userSpeaking/thinking/botSpeaking）状态机；字幕（60 条上限，delta 累积）；60 分钟硬上限（提前 60s 警告）；掉线 60s 窗口 >3 次 → network 结束，idle close 静默重连（新 session 带最近上下文）；插话打断（speech_started → cutIn 丢已排队音频+cancelResponse）；换音色 = 换 session（重连式）；任务卡（running/confirm/done/failed/cancelled）+ 屏上确认/取消。
- **CallPrompts**（213 行，纯逻辑）：系统指令构建（通话规则口语化约束 + SOUL.md/USER.md/MEMORY.md 人设文件（各限 3000/1500/3000 字）+ 最近 12 条对话（3000 字限）+ 派活说明）；最近上下文最后 12 条；短结果 1200 字限；任务工具三 spec。
- **CallVoices**（46 行）：12 个固定音色（中 10 英 2）；knownID 容错回退默认。
- **CallSettings**（225 行）：CallPrefs 宽容解码（unknown 字段保默认、unknown 音色回退）；CallEndpoint（URL 清洗 wss/去 query、model 白名单式校验）；Key 清洗（去空白、拒绝含空格/超长）+ 尾 4 位 hint；Keychain 存储。
- **CallErrorCode**：8 种致命错误 → 全中文人话文案；isKeyProblem 区分"去填 Key"引导。

## 8. 设计系统（Theme.swift + Common/）

- **令牌唯一来源**：全部语义色（bg/surface/overlay 两级/border 两级/fill/text 四级/accent 墨色系/controlTint 系统蓝独立于 accent/brand 红/destructive/warning/success/shadow 两级）、间距阶梯（4/8/12/16/20/24/32 + screenMargin/bubble 内边距 14×10）、圆角阶梯（chip 6 → composer 28，现代聊天尺度：card 14 / bubble 20 / sheet 24，无气泡尾角）、动画（standard/reduceMotion 降级）。**视图只引用令牌名，禁 hex/临时透明度/一次性圆角**——新值先进 Theme。
- 视觉身份：单色"墨"系（浅色近黑/深色近白），色彩只留给状态不做装饰；来源 OctopBot fork 设计令牌，与 HIG 冲突时 HIG 胜（44pt 目标、系统字阶）。
- ChatTimeFormatter：今天 09:30 / 昨天 / 1月2日 / 2025/12/31 四档。
- Haptics：仅关键动作（发送/挂断/批准/删除/标已读），一个词汇表。
- AnimatedAvatarView：AvatarMood（idle/thinking/executing(toolName)/waitingConfirmation/done/error/reconnecting）→ 对应 mp4 片段（routing 映射 thinking）；Reduce Motion → 静态 AvatarView。
- AvatarView：远端 icon 优先，否则首字 accent 方块（微信式圆角方）。

## 9. 测试（Tests/OctopNativeTests.swift，1005 行，~40 用例）

全部针对 **nonisolated 纯函数**（这正是把逻辑抽出 ChatState/DictationLogic/DeviceProbeLogic/CallPrompts 等的原因——不需要 socket/音频硬件即可测）：

| 测试类 | 覆盖 |
|---|---|
| BaseURLNormalizationTests | URL 规范化 5 组、agentPath 冒号编码 |
| ServerFrameDecodingTests | 全部帧型解码、harness/扁平 tool_result 双形态、HITL questions 嵌套、未知帧降级（含非 JSON） |
| ErrorEnvelopeTests | Octop 信封 / USER_DISABLED / FastAPI detail / setup_required / 垃圾体 |
| HistoryDecodingTests | 毫秒+秒时间戳、未来字段忽略、纯文本 content、displayMessages 折叠、hitl_pending boolean 降级、epoch 0、ISO 字符串、agent/login 解码 |
| MarkdownSegment/BlockTests | 代码围栏切分、六种块解析、未闭合围栏、残缺表格 |
| ExtraModelDecodingTests | 模型/上传/用量/知识库/Cron 触发文案/语音/偏好/agent 状态/ToolSettings 三形态/dashboard_push/线程 reasoning 字段 |
| VoiceCallTests | 音色回退、Key 清洗与 hint、端点清洗、CallPrefs 宽容解码、指令构建（人设/最近 12 条/任务开关/打招呼）、短结果截断、任务参数解析、错误映射（握手 status + 事件 code + idle close）、sessionConfig 质量省钱两模式、MicGate 门限 |
| CommonSupportTests | 退避曲线（1/2/4/8/16/30 封顶）、时间四档、JSON 访问器 |
| ChatStateDerivationTests | ChatTurnState 优先级、Draft key、滚动策略、工具参数格式化 |
| HistoryMergeTests | 合并保留排队/失败、同文对消一次、流式气泡仅 turn 活跃时保留 |
| CancelEscalationTests | 梯级 3/8/15s、状态门控、看门狗 120s、QueueGate |
| DictationLogicTests | 路由、分段拼接去重（重叠/无重叠/CJK/ASCII/全重听）、草稿合并 |
| DeviceProbeTests | 帧解析、在场三态、注册/拒绝 payload、能力灰显文案（unknown ≠ 已证不支持） |
| CrashRecordKindTests | 信号/异常/MX 诊断种类解析、垃圾数据文件名回退、文件名 epoch |
| MarkdownParseCacheTests | 冷/热命中未命中确定性计数、短输入绕过缓存、千条合成基准（冷 vs 热测时） |
| UploadGateTests | 上传预检纯函数：限制未知/无效放行、恰等放行、超限文案含 MB 数、不足 1 MB 的上限仍报 1 MB |
| ServerProfileLogicTests | route 六用例（内优先/外兜底/全不通 nil/锁定无视探测/未配置跳过/同通道 nil）、guessChannel 私有段+主机名+IPv6、明文提示、migrating 归类、profile 持久化 roundtrip |
| ChannelMonitorTests | 注入 probe+短阈值：transport 连续 2 次触发探测、成功清零、socket 3 次触发、冷却抑制+manual 绕过、锁定失败上报 unavailable、全不通无决策 |
| CacheScopeIsolationTests | 同 profile.id 同 scope、scope 不含 URL 片段（192.168/example.com/http）、不同 id 隔离 |

CI 中测试 `continue-on-error: true`（非阻断——模拟器环境不稳，见 commit cc978dd），但本地应全绿。

## 10. 工程与 CI

- **project.yml**：两 target（App + Tests，TEST_HOST 挂载）；Info.plist 关键项：ATS `NSAllowsArbitraryLoads: true`（自托管服务器可能局域网 http+IP——是否明文由用户输入决定）、后台模式 audio（通话/朗读）、五条权限文案（本地网络/相机/相册/麦克风/语音识别）、URL scheme、LaunchScreen（Mascot + 背景）。
- **build.yml**（单 job，macos-15-intel）：decode-assets（b64→二进制）→ 装 XcodeGen 2.42.0 → generate → 模拟器跑测试（非阻断）→ Release 无签名构建（`MARKETING_VERSION=0.0.${run_number}`）→ Payload 打未签名 IPA → artifact + master push 时 `gh release create`。
- **资产入库方式**：二进制（PNG/mp4）以 base64 文本入库避免 Git LFS，CI `scripts/decode-assets.sh` 还原（GNU/BSD base64 双兼容）。

## 11. 关键设计决策备忘（为什么这样做）

1. **done ≠ turn.ended**：busy 只被 turn.ended / turn_status inactive 释放——服务端 done 先到、turn 未释放，提前解锁会二次提交。
2. **连接成功以首帧为准**：握手被拒常为无码 1006；拒绝后按 HTTP 探因（chat 查 agent、session 查 /me）而非盲重试。代码中未实现主动探因 HTTP 调用，靠退避重连 + re-subscribe 校准。
3. **client_pending_id = 本地消息 ID**：重发复用同一 ID，服务端可幂等对账；配合 resend 双守卫防双击重复提交。
4. **合并而非替换**：每次刷历史都走 mergeNewest——本地排队/失败/流式气泡是历史里没有的事实，整表替换会闪没。
5. **offset 按 limit 推进**：服务端每存储行计数（含 tool 行与被丢行），按 messages.count 推进会漏行/重叠。
6. **停止永远走梯子**：任何一步都不本地宣告 turn 死亡；forceUnlock 只解锁 UI 并扣队列（QueueGate），服务端真相由 turn_status 裁决。
7. **看门狗只呈现**：120s 无帧横幅让用户选，客户端绝不自作主张重发或结束。
8. **HITL answeredHitlIds**：服务端在流开始前就标记 pause 已解决，同一 pending_id 二次 resume 只会收到 error chunk——本地集合从根上防重答。
9. **音频线程不跳主 actor**：上行 40ms 帧经 NSLock 保护的 task 直发（RealtimeClient.sendAudio + RealtimeClientBox），跳 MainActor 会引入排序/延迟问题。
10. **能力灰显不隐藏**（Wilson 规则）：404/405 才算证明不支持；网络失败不是证据；未证明 ≠ 不支持。
11. **零第三方依赖**：URLSession + AttributedString 全覆盖；Markdown 自研块级解析器（流式不完整降级是硬需求，第三方库不满足）。
12. **探测不执行**：ConnectAppsProbe 收到 device_tool_call 永远拒绝执行——在场证明 ≠ 授权执行。

## 12. 已知边界与待办

- **真机联调未做**：AUDIT Phase 5 明确——无真机/真服务端验证项如实列出；API.md 契约与目标服务器实际差异需连服务端用 openapi.json 或冒烟核对后回写。
- steer / queue_snapshot / delivery 等上游后续能力未作为实现前提（目标服务器未确认支持）；连续发送只用本地队列 + 现有 user_turn。
- ChatSocket 握手被拒后的 HTTP 主动探因（chat 查 agent / session 查 /me）在契约文档有、代码未实现，靠退避重连兜底。
- 团队（Teams）、专家市场 hub、线程分享、主动关怀设置、Agent 浏览器：契约在 docs，**未实现**（路线图范围内，待做）。
- Spaces / 设备工具执行 / 密码保险库 / 应用锁：**待定，需用户确认**，不列入计划。
- 会话列表 markRead 仍是乐观更新后整表 reload（AUDIT Phase 4 项，已列未修）。
- 通知 WS 的 device-tools 帧（非探测）解码为 .unknown 忽略——本版不实现设备工具执行。

## 13. 提交史脉络（20 commits，读代码时的演进索引）

```
284def9 v1 初版（完整功能面）
a8f84c0/8baf7fe CI 出未签名 IPA + 错误枚举补 Error 协议
989830c..3eaf731 CI 迭代（单 job、macos-15-intel runner、预装 XcodeGen）
0f2a13d 忙时本地发送队列
2a386a3/cc978dd 纯函数 nonisolated 化让测试可跑 + 测试非阻断
ecf9b5a 并发修复（nonisolated attachToolResult）
586d204 聊天可靠性与体验大改（审计 Phase 1–4 落地）
6fd1275/3d9cc3f CI 版本化 IPA 到 Releases + 0.0.x until stable
b1522f3 全局重样式、停止升级梯、混合听写、能力探测
4b95e77/2b4e978 ViewBuilder 语句与 Toggle tint 修复（回归修复）
```

版本策略：CI 版本 `0.0.{run_number}`（稳定前），project.yml 内标称 1.0.0。
