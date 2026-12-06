# MeshDesk 官网视觉设计规范（v1）

所有值以 [`site/tokens.css`](../site/tokens.css) 为唯一单源，禁止在 HTML/JS 中写内联 `style` 覆盖色值、字号、圆角或按钮高度。

## 1. 配色与双表面语义（Surface Tokens）
| Token | Dark (`[data-surface="dark"]`) | Light (`[data-surface="light"]`) | 用途 |
| :--- | :--- | :--- | :--- |
| `--bg` | `#030710` | `#f2faff` | 区块主背景 |
| `--surface` | `#0a1120` | `#ffffff` | 卡片 / 面板容器 |
| `--fg` | `#f2faff` | `#030710` | 主文字 |
| `--fg-muted` | `#8f9bb0` | `#4b5565` | 辅助说明文字 |
| `--accent` | `#7fc8ff` | `#0052cc` | 副标题与视觉高亮 |
| `--border` | `rgba(242,250,255,0.12)` | `rgba(3,7,16,0.10)` | 默认分割线 / 卡片描边 |
| `--border-strong` | `rgba(242,250,255,0.24)` | `rgba(3,7,16,0.22)` | 按钮边框 / 悬浮描边 |

## 2. 中英文字体混排与字重（严格 4px 倍数 × `400 / 500 / 700` 可变字体）
- **三套自托管 Variable WOFF2（全平台 100% 一致，告别 Windows 微软雅黑）**：
  - 英文/数字：`Inter-Variable.woff2`（`wght 400..700` + `opsz 14..32`，`unicode-range: U+0000-024F`）
  - 中文汉字：`NotoSansSC-Variable.woff2`（`wght 400..700` 真实可变字重，`unicode-range: U+3000-303F, U+4E00-9FFF, U+FF00-FFEF`）
  - 等宽/代码/按钮英文：`JetBrainsMono-Variable.woff2`（`wght 400..700`，按钮内中文自动无缝衔接 `Noto Sans SC` `500`）
- **中英文差异化排版节奏（`:lang(zh-CN)` vs `:lang(en)`）**：
  - 英文：`H1` 行高 `1.08` / 字距 `-0.03em`；正文 `16px / 24px`（`1.5`）
  - 中文：`H1` 行高 `1.20` / 字距 `-0.015em`；正文 `16px / 28px`（`1.75`，更疏朗透气）
  - 价格、KPI 与版本号统一开启 `font-variant-numeric: tabular-nums`（等宽数字对齐）。
- **字重严格 3 档**：**`400` (Regular)** 正文与大展示标题 · **`500` (Medium)** 按钮/导航/标签 · **`700` (Bold)** 品牌/卡片标题/水印。

| 层级 | Token | 字号（全 4px 倍数） | 行高 | 字重 |
| :--- | :--- | :--- | :--- | :--- |
| Display (H1) | `--fs-display` | `clamp(40px, 5vw, 64px)` | `1.08` | `400` |
| Section (H2) | `--fs-h2` | `clamp(32px, 3.5vw, 44px)` | `1.14` | `400` |
| Lead | `--fs-lead` | `clamp(20px, 2vw, 24px)` | `1.45` | `400` |
| Card (H3) | `--fs-h3` | `20px` | `1.30` | `700` |
| Body | `--fs-body` | `16px` | `1.60` | `400` |
| Small / UI | `--fs-sm` | `12px` | `1.40` | `400` / `500` |

## 3. 按钮规范（严格 4px 倍数 · 2 尺寸 × 2 形态）
- 尺寸：`.btn` 固定 **`48px`**（`padding: 0 24px`，`16px` 字号），`.btn-sm` 固定 **`36px`**（`padding: 0 16px`，`12px` 字号）。
- 形态：`.btn-primary`（当前表面反色实心）与 `.btn-secondary`（`1px solid var(--border-strong)` 描边）。
- 统一圆角 `--r-sm (8px)`、字重 `500`、`white-space: nowrap`。

## 4. 边距与圆角（严格 4px/8px 栅格 × 4 档圆角）
- 容器最大宽度：`1200px`，左右安全内边距：`32px`（移动端 `16px`）。
- 区块上下内边距统一：`--sp-9 (96px)`；卡片内边距统一：`--sp-5 (24px)` 或 `--sp-6 (32px)`；网格间距统一：`--sp-4 (16px)` 或 `--sp-5 (24px)`。
- 圆角严格 4px 倍数：`--r-xs (4px)` 徽章/胶囊、`--r-sm (8px)` 按钮、`--r-md (12px)` 卡片与图板、`--r-lg (16px)` 舞台与手机框。

## 5. 官方 × 极客互动模块规范（默认零噪音，触发见真技术）
1. **全局命令面板 `⌘K` / `Ctrl+K`**：导航栏仅保留 1 枚低调键帽；键盘 `↑/↓/Enter/Esc` 支持 `ping`（真测香港中继与镜像延迟）、`download`、`e2ee`、`relay`、`lang` 与 `coffee` 彩蛋。
2. **真 WebCrypto 加密显微镜**：位于架构区下方折叠入口，调用浏览器原生 `crypto.subtle` 生成实时 256-bit AES-GCM 密钥与随机 96-bit Nonce，演示「手机明文 → 中继真密文 → 电脑密钥还原」。
3. **基础设施实时探活**：官方香港中继卡片顶部实时探测 `https://relay.meshdeskai.com/_relay/health`（Nginx 仅向 `https://meshdeskai.com` 放行 CORS），展示真实版本与毫秒级 RTT。
4. **页脚聚光灯扫光 + 自建模式切换**：超大镂空 `MESHDESK` 随鼠标柔和扫光；开源自建卡片支持一键切换「自建口令」与「托管 `mdk1.*`」安装命令。
