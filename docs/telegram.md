# Telegram 直连 · Telegram direct connection

开发分支功能，关联 [#5](https://github.com/fjl-gj/meshdesk/issues/5)。首期每台电脑使用一个专用 Bot，只允许一个已确认的 Telegram 账号在私聊中操作。电脑需要保持运行，并能访问 Telegram Bot API。

## 中文

1. 在 [@BotFather](https://t.me/BotFather) 使用 `/newbot` 创建专用 Bot。需要独立会话时，在 BotFather 为该 Bot 启用私聊 Topics。已有 Webhook 或其他轮询进程会导致冲突，请使用独立 Bot。
2. 在 Studio 的「设备连接 → 第三方直连 → Telegram Bot」输入 Token，勾选可访问的具体目录。项目权限由「设置 → 服务与目录」管理。选择父目录不会自动把其他工作目录加入 Telegram。代理可留空或填写不含凭证的 HTTP、HTTPS、SOCKS5 地址。
3. 扫描两分钟内有效的二维码或打开一次性链接，在 Telegram 点击 Start。在 Studio 核对账号及数字 ID 后确认绑定。认不出该账号就取消并重新生成链接。不要分享二维码、Token 或包含它们的截图。
4. 发送 `/menu`。从「项目」进入会话或选择智能体创建会话。启用了 Topics 时，进入会话会按需创建或复用独立话题，普通聊天区仅作导航。未启用时请先选择目标并核对电脑、项目编号、智能体和会话标识，然后再发文字。项目列表中的 P1、P2 等编号对应已选目录的顺序。
5. `/list` 查看最近会话，`/search 关键词` 搜索，`/running` 查看运行和排队任务，`/history` 查看最近三轮，`/pending` 查看待审批。项目菜单中可切换订阅。跨端订阅只发送状态，审批请在 Studio 或 MeshDesk Go 处理。
6. 如已删除原话题，可在「权限设置」中重置话题关联，再次选择会话。重置或切换话题模式会取消该连接发起的运行中及排队请求。解绑会删除本地凭证和关联，不会删除 Telegram 上已有的消息。Token 泄露时请在 BotFather 撤销。

权限取项目授权与渠道上限中更严格的一方。默认对话以只读模式执行。仅通知模式可以管理所选项目的订阅，不能查看会话或执行任务。只允许私聊文本和受限按钮，暂不支持群聊、文件、Telegram 内审批或单 Bot 聚合多台电脑。

消息经过 Telegram 云端，不经过 MeshDesk 中继。请使用 MeshDesk Go 处理敏感内容。Token 使用系统凭证库保存，系统凭证库不可用时只保留到进程退出。话题关联、授权目录和去重位置保存在本机。超过 5 分钟的旧消息不会启动任务。操作按钮 15 分钟失效，重启后请用 `/menu` 刷新。系统在执行前持久化消费位置，异常退出时不会自动重放结果不确定的请求，请先检查任务状态。

## English

This feature is on the development branch. Use one dedicated bot per always-on computer and a single verified Telegram account in private chat.

1. Create a bot with `/newbot` in [@BotFather](https://t.me/BotFather). Enable private chat Topics for independent conversations. Another poller or an existing webhook will conflict.
2. Open **Studio → Devices → Direct integrations → Telegram Bot**. Enter the token and explicitly select each workspace. An optional HTTP, HTTPS or SOCKS5 proxy must omit credentials. Choose English messages if needed.
3. Open the two-minute link or scan the QR code, tap Start, and verify the numeric Telegram account ID in Studio before confirming. Cancel if you do not recognize it. Never share the token or pairing link.
4. Use `/menu`, `/projects`, `/list`, `/search query`, `/new`, `/running`, `/history` or `/pending`. Select a project and session or choose an agent to start a new one. A linked topic has a fixed destination. In plain chat check the selected computer, project number, agent and session before sending text. Subscriptions provide status only. Approve requests in Studio or MeshDesk Go.
5. Use Settings to reset deleted topic links. Resetting or changing topic mode cancels work owned by this connection. Disconnect removes local credentials and links. It leaves Telegram history intact. Revoke leaked tokens in BotFather.

The stricter of the workspace permission and channel limit applies. Chat defaults to read-only execution. Notifications-only access cannot open sessions or submit tasks. Group chats, file transfer, in-chat approval and routing one bot across multiple computers are outside this phase.

Telegram processes messages in its cloud. Use MeshDesk Go for sensitive work. The operating system keyring stores the token. If unavailable, pairing lasts only for this process. Messages older than five minutes are ignored. Buttons expire after fifteen minutes or restart. The update cursor is saved before execution to avoid replay. Check task status before resubmitting after a crash.
