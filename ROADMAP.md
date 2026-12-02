# MeshDesk Roadmap

- **v0.3.x**：端到端加密（X25519 + AES-256-GCM + 防重放签名）、单端口零知识 Relay、基础多智能体 Bridge
- **v0.4.x**：内置本机 Web 控制台、Bridge & Relay 在线一键更新
- **v0.5.x**：官方项目目录分组、真实标题与子代理过滤、模型对称与实时切换、Markdown 渲染与本地时区修正
- **v0.6.x**：彻底品牌重构为 **MeshDesk**（`com.meshdesk.app`、`meshdesk-pair://`、`~/.meshdesk`、`meshdesk-relay.service`）、思源黑体与极简原生工具风格 Web 控制台
- **v0.7.x（当前）**：
  - Relay 新增 `/_relay/nodes` 在线节点与状态监控接口
  - Bridge 升级「智能体 / 设备连接（云端&局域网双模切换） / 云端中继（多中继池 + 批量测速 + 精准诊断 + 热切换）」三菜单
  - Android 端升级底部悬浮胶囊导航（左圆钮扫码 + 主机 / 会话 / 云端 / 我的）与 E2EE 一键同步电脑多中继
- **Next (`v0.8.0+`)**：
  - 接入远程交互式 Shell / `dsh` Provider（PTY 流式终端）
  - 完善 Claude Code 历史会话、项目分组与模型发现
  - 支持更多 AI Coding Agents 与自定义工作流插件
