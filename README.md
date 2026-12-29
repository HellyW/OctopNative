# OctopNative

Octop 的 iOS 原生客户端（SwiftUI），连接用户自托管的 Octop 服务器。
从零重写，不复用旧客户端代码；旧项目只作规格参照。

## 形态

微信式双 Tab，系统原生 TabBar：

- **会话** — 微信式会话列表：一行一个专家（头像、名称、最后一句预览、时间、未读角标、置顶优先），顶部搜索（专家名/线程标题本地过滤），下拉刷新。点进会话打开该专家最近线程的聊天页（无线程自动新建），聊天页内可打开历史线程列表切换/新建/置顶/删除。左滑/长按可标为已读、看专家详情。
- **设置** — 账号与偏好、知识库、定时任务、用量统计、语音、当前服务器、退出登录、关于/版本。

聊天页 push 后隐藏 TabBar，返回恢复。TabBar 不自绘：部署目标 iOS 17 用经典 `TabView` + `tabItem`，在 iOS 26 上系统自动呈现液态玻璃（Liquid Glass），代码里没有 availability 分叉自绘玻璃效果。

## 技术定版

- SwiftUI + Swift 并发（`async/await`、`AsyncStream`），最低 **iOS 17**，Swift 5.9+
- **零第三方依赖**：URLSession HTTP + `URLSessionWebSocketTask` + Keychain + AttributedString Markdown
- Bundle ID `com.hellyw.octopnative`，显示名 **Octop**
- 工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 从 `project.yml` 生成（`.xcodeproj` 与 `App/Info.plist` 不入库）
- 未签名 IPA 自签安装，GitHub Actions macOS runner 构建

## 架构

```
App/
  OctopNativeApp.swift        入口 + 根视图（登录态切换、双 Tab）
  Core/
    APIClient.swift           URLSession、Bearer 鉴权、X-Octop-Access-Token
                              滑动续期拦截、错误信封解码、Base URL 规范化、
                              HITL resume 的 SSE 增量读取
    KeychainStore.swift       token / 服务器配置 / 缓存资料存 Keychain
    Models.swift              宽容解码模型 + ServerFrame（WS 帧枚举，
                              未知帧降级 .unknown 不崩）
    ChatSocket.swift          chat WS：?token= 连接、25s ping 心跳、
                              指数退避重连、重连后 re-subscribe
    SessionSocket.swift       通知 WS（dashboard_push）：前台刷未读、
                              后台本地通知
    ExtraModels.swift         模型/上传/用量/知识库/Cron/语音/工具开关
                              等宽容解码模型
    VoiceServices.swift       端侧语音听写（Speech）+ 回复朗读（TTS）
    VoiceCall/                语音通话：RealtimeClient（DashScope WS）、
                              CallAudioEngine（16k 上行/24k 下行/回声消除）、
                              VoiceCallEngine（状态机+任务转交）、
                              CallPrompts/CallVoices/CallSettings
    SharedViews.swift         加载/空状态/错误提示统一组件
    Common/                   公共层：Theme 设计令牌（语义颜色/间距/
                              圆角/动画曲线，Reduce Motion 降级）、
                              AvatarView/UnreadBadge/ChatTimeFormatter、
                              Haptics 触感、PressableButtonStyle 按压反馈、
                              SocketReconnectPolicy/WebSocketURL（chat 与
                              通知 socket 共用心跳与退避重连）、
                              JSON 宽容访问器
    AppSession.swift          会话恢复（仅 401 / 403 USER_DISABLED 登出）、
                              登录 / MFA / 登出、通知 socket 生命周期
  Features/
    Auth/LoginView.swift      服务器校验（/api/health + captcha 配置）→
                              账号密码 → MFA 验证码
    Agents/ConversationsView.swift
                              会话列表（专家聚合最近线程/未读/预览）
    Threads/ThreadListView.swift
                              历史线程（新建/置顶/删除，409 提示）
    Chat/                     历史分页（offset、history_loading 轮询）、
                              WS 流式渲染（token/reasoning/工具卡折叠）、
                              发送/停止、HITL 审批/问答卡、Markdown 基础渲染、
                              附件上传/预览、模型与模式、草稿、失败重发、
                              语音输入、回复朗读
    Agents/AgentDetailView.swift
                              专家状态/启停重载/工具开关
    Settings/                 账号与偏好/改密、知识库、定时任务、
                              用量统计、语音配置
Tests/                        Base URL、帧解码、错误信封、历史宽容解码
docs/
  API.md                      接口契约基线（Octop 1.0.3b4）
  API-INVENTORY.md            接口清单与原生模块划分
```

服务端 Base URL 由用户在登录时输入、存 Keychain，代码中不硬编码任何服务器地址或凭据。

### ATS 说明

`Info.plist` 设置了 `NSAllowsArbitraryLoads: true`。原因：Octop 是自托管服务，
用户服务器可能在局域网以 http 明文 + IP/端口形式提供（无公网证书），
ATS 默认会拦截这类连接。是否使用明文由用户输入的地址决定；公网部署仍建议 https。

## 应用配置

- 显示名 Octop，Bundle ID `com.hellyw.octopnative`，版本 1.0.0（build 1），
  URL scheme `octopnative://`，最低 iOS 17，iPhone/iPad 通用。
- App 图标用 OctopBot fork 的 `assets/images/icon.png`（1024 单尺寸，
  `App/Assets.xcassets/AppIcon.appiconset`）；启动屏为品牌吉祥物
  （`LaunchMascot`）+ 浅/深色背景（`LaunchBackground`），wordmark 资源
  （`LaunchWordmark`，含深色变体）随包备用。
- 聊天页顶部为 Muse 式身份区：动态章鱼头像（fork
  `assets/avatar/octopus-*.mp4` 六状态短片，静音循环播放）+ 状态胶囊，
  显示当前专家与实时阶段；Reduce Motion 时回退静态专家头像。
- 权限文案：本地网络、相机、相册、麦克风、语音识别；后台模式 audio
  （语音通话/朗读）。拷入的二进制资源：6 个头像 mp4（共约 172K）、
  图标、吉祥物与 wordmark PNG。

## 构建

本地（需 macOS + Xcode 15+）：

```bash
brew install xcodegen
xcodegen generate
open OctopNative.xcodeproj
```

CI（`.github/workflows/build.yml`）：

- `test` job：macos runner 装 XcodeGen 生成工程，模拟器跑单元测试
- `build-ipa` job：`xcodebuild` 关签名（`CODE_SIGNING_ALLOWED=NO`）编译，
  打包 `Payload/` 为未签名 IPA 上传 artifact，自行签名安装

注意：workflow 文件推送到 GitHub 可能受 GitHub App 的 workflow 权限限制，
如推送被拒需在网页端补建或调整授权。

## 与 OctopBot 的关系

[OctopBot](https://github.com/HellyW/OctopBot) 是此前 fork 的 Expo/React Native
客户端（alpha.84），功能面很广（主聊调度台、Spaces、设备工具、语音通话等），
但跨平台层带来的回归与手感问题促使本次大改：**参照其接口契约与产品规格，
用 SwiftUI 从零重写 iOS 原生客户端**。本仓库不包含、不复用 OctopBot 的代码；
`docs/API.md` 的契约内容整理自其 `docs/api-contract.md` 并注明来源与版本。

## 第一版功能清单

- 登录：服务器校验、账号密码、验证码提示、MFA、会话恢复（离线不掉线）、token 滑动续期、Keychain 存储
- 会话：微信式列表（预览/时间/未读/置顶/搜索/下拉刷新）、标为已读、专家详情（状态/启停/重载/工具开关）
- 聊天：历史分页、WS 流式（token/思考/工具卡）、发送/停止、HITL 审批/问答、Markdown
- 附件：照片/文件上传（multipart）、待发附件移除/重试、图片鉴权预览、文件下载 QuickLook 打开
- 模型与模式：模型选择（旧服务器自动隐藏）、对话模式（问答/计划/执行）、思考开关，PATCH 线程保存并随每轮发送
- 消息操作：长按复制/分享、发送失败重发、草稿按线程本地持久化、忙时本地排队发送、智能滚动（阅读模式不拽底 + 回到底部）、断线重连自动恢复同步、Markdown 块级渲染（标题/列表/引用/表格/代码复制）
- 通知：通知 WebSocket，前台刷新未读、后台本地通知
- 设置：显示名、修改密码、语言偏好、知识库（列表/文档树/预览/上传/新建文本/删除/重新索引）、定时任务（按专家列/启停/立即运行/删除/新建）、用量统计（旧服务器显示不支持）、语音配置
- 语音：输入框端侧听写、回复朗读（服务端 TTS）
- 语音通话：聊天页电话按钮进入全屏通话页，手机直连通义千问实时模型
  （DashScope，需用户自备 Key 存钥匙串、按自己账户计费，不经 Octop
  服务器）；12 个音色（默认/专家专属、通话中可切换）、字幕、打断、
  静音/扬声器、省钱模式（文字回复本机朗读）、断线重连、60 分钟上限；
  通话中派活经 function call 转交回当前专家当前线程执行（一次一件），
  步骤/确认/结果回通话播报，完整内容在聊天里
- 体验：空/加载/错误状态统一、深色模式跟随系统、Dynamic Type

## 原则与路线图

**遵循 Octop 官方逻辑，只优化交互和体验。** 每个专家有自己的线程，
用户直接与专家对话；不做旧版的主聊-专家分配逻辑（主聊调度台、
分类专家、分诊派发、路由经验全部不复刻）。

后续只做官方接口范围内的体验完善（如专家市场、线程分享、主动
关怀设置等，以官方契约为准）。语音通话是用户已确认的例外：通话
大脑是通义实时模型，但任务仍转交回当前专家线程。Spaces、设备
工具、Agent 浏览器、密码保险库等官方没有的自有逻辑：**待定，
需用户确认**，不列入计划。

## 接口文档

- [docs/API.md](docs/API.md) — 契约基线（Octop 1.0.3b4）
- [docs/API-INVENTORY.md](docs/API-INVENTORY.md) — 接口清单与取舍
- [docs/AUDIT-2026-12-30.md](docs/AUDIT-2026-12-30.md) — 会话体验审计与改造方案（服务端零改动）
