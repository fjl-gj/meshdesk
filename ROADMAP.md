# MeshDesk Roadmap

- **v0.3.x**：端到端加密（X25519 + AES-256-GCM + 防重放签名）、单端口零知识 Relay、基础多智能体 Bridge
- **v0.4.x**：内置本机 Web 控制台、Bridge & Relay 在线一键更新
- **v0.5.x**：官方项目目录分组、真实标题与子代理过滤、模型对称与实时切换、Markdown 渲染与本地时区修正
- **v0.6.x**：彻底品牌重构为 **MeshDesk**（`com.meshdesk.app`、`meshdesk-pair://`、`~/.meshdesk`、`meshdesk-relay.service`）、思源黑体与极简原生工具风格 Web 控制台
- **v0.7.x**：
  - Relay 新增 `/_relay/nodes` 在线节点与状态监控接口
  - Bridge 升级「智能体 / 设备连接 / 云端中继」三菜单、多中继池、LAN ARP/ADB 设备识别与永久正式 Release 签名
  - Android 端升级底部悬浮胶囊导航、E2EE 多中继同步与 App 内流式 OTA 安装器
- **v0.8.x**：
  - 接入 **DeepSeek Harness (`dsh`)** Provider、E2EE 图片上传、代码块一键复制、流式中断与任务完成系统通知
  - 建立组件级独立版本清单（`versions.json` → `release-manifest.json` SHA-256 校验）、云端 `RELAY_DISABLE_UPDATE=1` 开关、客户端与云端更新入口拆分，以及 APK 按版本缓存 + HTTP `Range` 断点续传 + 切后台不重下
- **v0.9.x（当前）**：
  - 手机端项目与会话极简视觉重塑（「最近 / 项目」双视图、项目直达新建、长按置顶/隐藏、静默刷新、首句自动同步标题）
  - 对话内侧滑抽屉秒切会话 + 多会话后台并发流保活 + 工具调用折叠时间线
  - 双端免 `api.github.com` 镜像直查更新与可编辑持久化加速地址
- **Next**：
  - 完善 Claude Code 与 DeepSeek (`dsh`) 本地历史会话与模型列表发现
  - 支持高危命令远程审批（Human-in-the-Loop）与自建 Relay HTTPS/TLS 反代模板
