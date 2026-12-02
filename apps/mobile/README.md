# MeshDesk Mobile (Flutter / Android)

- **Package / Application ID**：`com.meshdesk.app`
- **默认字体**：优先思源黑体（`Noto Sans SC` / `Source Han Sans SC`），支持深空暗色与陶瓷浅色双主题

## 功能结构（底部悬浮胶囊导航）

- **左侧独立圆钮「扫码」**：一键扫描 `meshdesk-pair://`（局域网或云端）一次性 E2EE 配对码
- **主机**：管理多台已配对电脑（支持置顶、重命名、备注、复制地址、删除）
- **会话**：直达当前活跃主机的项目分组会话列表（多主机顶部快速切换），支持实时切换模型、Markdown 排版、产物预览与保存（`Download/MeshDesk/`）
- **云端**：管理多台云端中继服务器，支持精准故障诊断、保存前测试连接、从电脑 E2EE 一键同步中继池以及手机端远程一键升级云端 Relay
- **我的**：主题切换、GitHub Releases 在线检查更新（支持镜像加速）与协议说明

## 本地构建

```powershell
flutter pub get
flutter analyze
flutter test
flutter build apk --release --target-platform android-arm64
```
