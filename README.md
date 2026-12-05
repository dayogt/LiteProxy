# LiteProxy

An ultra-lightweight (~1.5 MB), native macOS SwiftUI menu bar & dashboard proxy client powered by the **Mihomo (Clash.Meta)** kernel.

## Features
- **Pure SwiftUI, Zero WebView / Electron**: Native macOS `MenuBarExtra` (`LSUIElement`) + full **Dashboard** window with minimal RAM footprint.
- **Bilingual UI (中文 / English)**: Instant language switching (`中文` / `EN` / `System`) across both the menu bar popover and dashboard window.
- **Sortable Node Dashboard**: View node status, protocol, UDP support, latency (`ms`), Cloudflare download throughput, live per-node speed, and active connection counts. Click any column header to sort, search/filter, refresh, or switch nodes.
- **Inline & `proxy-providers` Support**: Works seamlessly with both inline `proxies:` and HTTP `proxy-providers:` YAML profiles.
- **System Proxy & Tailscale-Safe TUN Mode**: One-click macOS System Proxy and privileged TUN transparent proxy with built-in Tailscale conflict prevention (`100.64.0.0/10`, `*.ts.net`) and separate non-root / setuid-root kernel handling.
- **Streaming & AI Unlock Checker**: Concurrent exit IP (`ipinfo.io`) and unlock checks for ChatGPT, Claude, Gemini, Netflix, YouTube, Disney+, and TikTok.

## Build & Run
```bash
./build_app.sh
open build/LiteProxy.app
```

To install into `/Applications`:
```bash
cp -R build/LiteProxy.app /Applications/
open /Applications/LiteProxy.app
```

## Requirements
- macOS 13+ (Apple Silicon & Intel)
- A `mihomo` binary placed at `~/.liteproxy/bin/mihomo`, `/usr/local/bin/mihomo`, or `/opt/homebrew/bin/mihomo`
- YAML proxy profiles placed in `~/.liteproxy/profiles/` (or imported directly via the UI)
