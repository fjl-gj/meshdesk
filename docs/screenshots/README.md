# MeshDesk Screenshots Guide / 截图存放说明

Drop sanitized PNG/JPG screenshots into this folder, then uncomment or embed them in `README.md` and `README.zh-CN.md`.

## Recommended Filenames / 建议截图清单

| Filename | View / 界面 | Suggested Width |
|---|---|---|
| `desktop-console.png` | Windows Desktop Console (`MeshDesk.exe`) — Agents & Devices | ~1080px |
| `mobile-sessions.png` | Android Sessions Hub (Recent / Projects + live running indicator) | ~400px (portrait) |
| `mobile-chat.png` | Android Chat View (Model + Reasoning Effort pills + Markdown + Tool trace) | ~400px (portrait) |
| `mobile-hosts-official.png` | Android Hosts Dual-Tab (`自建主机` / `官方远控` — Codex QR + Antigravity) | ~400px (portrait) |
| `mobile-relay.png` | Android Cloud Relay Pool (Multi-relay speed test & 1-click upgrade) | ~400px (portrait) |

## Privacy Checklist Before Committing / 上传前脱敏检查

- Mask or blur **public VPS IP / domain** and **Relay Secret**.
- Do not include an active **`meshdesk-pair://` QR code** or real paired device IDs.
- Blur personal emails or sensitive local workspace paths if visible.

## Ready-to-Paste Markdown Block / 嵌入示例

```markdown
<p align="center">
  <img src="docs/screenshots/desktop-console.png" alt="MeshDesk Desktop Console" width="760" />
</p>
<p align="center">
  <img src="docs/screenshots/mobile-sessions.png" alt="Mobile Sessions" width="230" />
  <img src="docs/screenshots/mobile-chat.png" alt="Mobile Chat" width="230" />
  <img src="docs/screenshots/mobile-hosts-official.png" alt="Official Remote Tab" width="230" />
</p>
```
