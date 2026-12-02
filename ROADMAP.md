# MeshDesk Roadmap

- **v0.3.x**: 端到端加密（X25519 + AES-256-GCM + 防重放签名）、单端口零知识 Relay、基础多智能体 Bridge
- **v0.4.x**: 内置本机 Web 控制台（智能体管理 / 连接管理维护）、Bridge & Relay 在线一键更新
- **v0.5.x**: 官方项目目录分组、真实标题与子代理过滤、模型列表对称与实时切换、Markdown 渲染与本地时区修正
- **v0.6.0（当前）**: 彻底品牌与架构重塑为 **MeshDesk**（统一包名 `com.meshdesk.app`、协议 `meshdesk-pair://`、配置目录 `~/.meshdesk`、服务 `meshdesk-relay.service`）
- **Next (`v0.7.0+`)**:
  - 接入远程交互式 Shell / `dsh` Provider（PTY 流式终端）
  - 完善 Claude Code 历史会话与模型发现
  - 支持更多 AI Coding Agents 与自定义命令行工作流插件
