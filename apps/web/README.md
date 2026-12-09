# MeshDesk AI Web Mobile / PWA (Experimental Beta)

Zero-build, static Progressive Web App for iOS Safari, iPadOS, and mobile/desktop browsers.

## Features
- **Zero-Knowledge E2EE**: Pure JS RFC 7748 X25519 + WebCrypto HKDF-SHA256 + AES-256-GCM + HMAC-SHA256 V2 request signing.
- **Full Remote Workflow**: Pair via `meshdesk-pair://` link (or camera QR scan when supported), multi-agent sessions, live SSE streaming chat with collapsible reasoning/tool trace, HITL approval banner, Git status & diff viewer, and E2EE remote terminal.
- **iOS PWA Ready**: `manifest.json`, safe-area insets, Dark/Light themes, self-hosted variable fonts.

## Local Preview
Serve `apps/web` over static HTTP (or deploy directly to `https://app.meshdeskai.com/`):

```bash
npx serve apps/web -l 4173
```
