# Agent artwork

The Android app loads first-party artwork locally. Black and white variants use the surrounding surface brightness. Use brand marks only to identify their respective providers. All files come directly from their publishers except for the PNG conversion described below.

| Provider | Local files | Source |
|---|---|---|
| ChatGPT, OpenAI | openai-light.svg, openai-dark.svg | [OpenAI brand](https://openai.com/brand/) · [Blossom Black and White SVGs](https://assets.ctfassets.net/kftzwdyauwt9/1HZOG40P2AQ264b9J2jklX/c16adce3ceff2f2c98669a1c5e100dd9/OpenAI-logos.zip) |
| Codex | codex.png | [Codex](https://openai.com/codex/) · [App icon](https://images.ctfassets.net/kftzwdyauwt9/YgXvGzKvVcDvpJGOFyroe/777616dd860276400c9c955688dce373/codex-app.png.png) |
| Antigravity | antigravity.png | [Product logo](https://antigravity.google/assets/image/antigravity-logo.png) |
| Claude | claude.svg | [Claude](https://claude.com/icon.svg) |
| DeepSeek, dsh | deepseek.svg | [DeepSeek Chat](https://fe-static.deepseek.com/chat/favicon.svg) |
| Gemini | gemini.png | [Google Gemini](https://www.gstatic.com/lamda/images/gemini_sparkle_4g_512_lt_f94943af3be039176192d.png) |
| OpenCode | opencode-light.svg, opencode-dark.svg | [Brand assets](https://opencode.ai/brand) · [Light](https://opencode.ai/brand/files/opencode-logo-transparent-light.svg) · [Dark](https://opencode.ai/brand/files/opencode-logo-transparent-dark.svg) |
| WorkBuddy | workbuddy.png | [WorkBuddy](https://www.workbuddy.cn/) · [Logo](https://assets.workbuddy.cn/web/workbuddy/1897212bfc74ae5be048724b8c0e4a6cce95205b/assets/logo.svg) |

WorkBuddy uses a 256 px PNG render of its SVG. The mobile SVG loader does not support this file's Display P3 notation and blend filters. The PNG uses the SVG's own sRGB fallback attributes, omitting the inline Display P3 overrides at render time with resvg-js 2.6.2. The geometry and gradients come from the source file.

Keep the provider selector independent of project folders and decorative character art. Illustrations based on the community's AI personifications are unofficial and never identify a provider or a connection by themselves.
