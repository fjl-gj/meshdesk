# Telegram 直连 · Telegram direct connection

开发分支功能，关联 [#5](https://github.com/fjl-gj/meshdesk/issues/5)。首期每台电脑使用一个专用 Bot，只允许一个已确认的 Telegram 账号在私聊中操作。电脑需要保持运行，并能访问 Telegram Bot API。

## 中文

1. 在 [@BotFather](https://t.me/BotFather) 使用 `/newbot` 创建专用 Bot。已有 Webhook 或其他轮询进程会导致冲突，请使用独立 Bot。
2. 在 Studio 的「设备连接 → 第三方直连 → Telegram Bot」输入 Token，新绑定默认跟随 Studio 的项目范围。也可关闭跟随，单独勾选目录。已有绑定保留原选择，无需重新扫码。代理可留空或填写不含凭证的 HTTP、HTTPS、SOCKS5 地址。
3. 扫描两分钟内有效的二维码或打开一次性链接，在 Telegram 点击 Start。在 Studio 核对账号及数字 ID 后确认绑定。认不出该账号就取消并重新生成链接。不要分享二维码、Token 或包含它们的截图。
4. 发送 `/menu`。从「项目」进入会话或选择智能体创建会话。启用了 Topics 时，进入会话会按需创建或复用独立话题，普通聊天区仅作导航。未启用时请先选择目标并核对电脑、项目编号、智能体和会话标识，然后再发文字。项目列表中的 P1、P2 等编号对应已选目录的顺序。
5. `/list` 查看最近会话，`/search 关键词` 搜索，`/running` 查看运行和排队任务，`/history` 查看最近三轮，`/pending` 查看待审批。项目菜单中可切换订阅。跨端订阅只发送状态，审批请在 Studio 或 MeshDesk Go 处理。
6. 如已删除原话题，可在「权限设置」中重置话题关联，再次选择会话。重置或切换话题模式会取消该连接发起的运行中及排队请求。解绑会删除本地凭证和关联，不会删除 Telegram 上已有的消息。Token 泄露时请在 BotFather 撤销。

### 消息语言、账号与独立话题

- Bot 的新菜单、提示和任务通知默认跟随 Studio，包括旧版绑定。可在「权限设置 → Bot 消息语言」固定为简体中文或英文。切换语言不会清空当前会话，发送 `/menu` 即可获取新菜单。模型回答和历史消息保留原文。
- 确认前显示昵称、可用的 @用户名和完整数字 ID，确认后只显示 ID 末四位。旧绑定收到本人私聊消息或按钮操作后会更新显示名。昵称仅用于显示，授权仍核对数字 ID。
- 新绑定默认勾选「自动开启独立话题」，确认账号后才会尝试开启。已有普通私聊连接可直接点「开启独立话题」并确认，无需重新绑定。切换前请等此连接发起的任务结束。
- Studio 只请求开启 [Telegram 私聊话题](https://core.telegram.org/bots/api#setmysettings)，并回查是否生效。确认失败时保留普通私聊。可重试，或在 BotFather 手动开启私聊 Topics 后再点「开启独立话题」。取消勾选和解绑都不会关闭 Telegram 端的 Topics。

在「设置 → 服务与目录 → 已发现的会话项目」可选择仅手动授权、自动允许续聊（只读执行），或自动允许操作（可修改代码）。全新安装默认只读续聊。升级保留已有范围，未设置自动模式的旧配置继续手动授权。自动模式对本机、已配对设备、微信和选择跟随的 Telegram 生效，包含以后发现的会话项目。仅匹配存在的具体工作目录，排除用户主目录、磁盘根目录和网络共享路径。手动限制优先。终端、外部 API 和工作树管理仍需手动授权。

各话题的回执分别重试。待发送回执积压到 64 条时，需要回执的新任务不会启动。恢复连接后请查看拒绝提示，核对任务状态，再决定是否重发。

权限取项目授权与渠道上限中更严格的一方。默认对话以只读模式执行。仅通知模式可以管理所选项目的订阅，不能查看会话或执行任务。只允许私聊文本和受限按钮，暂不支持群聊、文件、Telegram 内审批或单 Bot 聚合多台电脑。

消息经过 Telegram 云端，不经过 MeshDesk 中继。请使用 MeshDesk Go 处理敏感内容。Token 使用系统凭证库保存，系统凭证库不可用时只保留到进程退出。话题关联、授权目录和去重位置保存在本机。超过 5 分钟的旧消息不会启动任务。操作按钮 15 分钟失效，重启后请用 `/menu` 刷新。系统在执行前持久化消费位置，异常退出时不会自动重放结果不确定的请求，请先检查任务状态。

## English

This feature is on the development branch. Use one dedicated bot per always-on computer and a single verified Telegram account in private chat.

1. Create a bot with `/newbot` in [@BotFather](https://t.me/BotFather). Another poller or an existing webhook will conflict.
2. Open **Studio → Devices → Direct integrations → Telegram Bot**. Enter the token. New bindings follow Studio projects by default. Turn this off to select individual directories. Existing bindings keep their selection and can opt in without pairing again. An optional HTTP, HTTPS or SOCKS5 proxy must omit credentials.
3. Open the two-minute link or scan the QR code, tap Start, and verify the numeric Telegram account ID in Studio before confirming. Cancel if you do not recognize it. Never share the token or pairing link.
4. Use `/menu`, `/projects`, `/list`, `/search query`, `/new`, `/running`, `/history` or `/pending`. Select a project and session or choose an agent to start a new one. A linked topic has a fixed destination. In plain chat check the selected computer, project number, agent and session before sending text. Subscriptions provide status only. Approve requests in Studio or MeshDesk Go.
5. Use Settings to reset deleted topic links. Resetting or changing topic mode cancels work owned by this connection. Disconnect removes local credentials and links. It leaves Telegram history intact. Revoke leaked tokens in BotFather.

### Message language, identity and topics

- New menus, prompts and task notifications follow Studio by default, including for existing connections. Choose Chinese or English under **Settings → Bot message language** to override this. Send `/menu` for a fresh menu. Switching languages keeps the current session and leaves model answers and history unchanged.
- Verify the display name, optional @username and full numeric ID when pairing. Studio then shows only the last four digits. Existing connections refresh the name on the next private message or button press from the owner. Authorization still uses the numeric ID.
- New connections request topics by default after account confirmation. On an existing private chat, select **Enable topics** and confirm. Wait for tasks from this connection to finish before switching modes. Pairing again is unnecessary.
- Studio requests only [private chat topics](https://core.telegram.org/bots/api#setmysettings) and checks the result. If verification fails, private chat remains available. Retry or turn on Topics in BotFather and select **Enable topics** again. Disabling topics locally or disconnecting leaves the Telegram bot setting intact.

Studio offers manual access, read-only chat or control for discovered session projects. New installations start with read-only chat. Upgrades keep existing settings, including manual access on older installations. Automatic access applies to Studio, paired devices, WeChat and opted-in Telegram accounts, including future projects. It matches exact existing working directories and excludes the home directory, filesystem roots and UNC paths. Manual restrictions take precedence. Terminals, external API calls and worktree management still require explicit authorization.

Receipts retry independently. With 64 outstanding receipts, new tasks requiring a receipt are declined. Check the notice and task status after reconnecting before resending.

The stricter of the workspace permission and channel limit applies. Chat defaults to read-only execution. Notifications-only access cannot open sessions or submit tasks. Group chats, file transfer, in-chat approval and routing one bot across multiple computers are outside this phase.

Telegram processes messages in its cloud. Use MeshDesk Go for sensitive work. The operating system keyring stores the token. If unavailable, pairing lasts only for this process. Messages older than five minutes are ignored. Buttons expire after fifteen minutes or restart. The update cursor is saved before execution to avoid replay. Check task status before resubmitting after a crash.
