# MeshDesk Mobile (Flutter / Android)

- **Package / Application ID**: `com.meshdesk.app`
- **Core Features**:
  - 扫描 `meshdesk-pair://` 一次性 E2EE 安全配对码，端到端加密操控远程开发机
  - 按项目目录折叠分组管理 Antigravity / Codex / Claude 会话
  - 支持会话内实时模型切换、Markdown 渲染、产物预览与保存（`Download/MeshDesk/`）
  - 内置 GitHub Releases（`fjl-gj/meshdesk`）在线检查更新与镜像加速下载

## 本地构建

```powershell
flutter pub get
flutter analyze
flutter test
flutter build apk --release --target-platform android-arm64
```
