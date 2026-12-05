# LiteProxy

An ultra-lightweight (~2 MB), native macOS SwiftUI menu bar & dashboard proxy client powered by the **Mihomo (Clash.Meta)** kernel.

## Features
- **Pure SwiftUI, Zero WebView / Electron**: Native macOS `MenuBarExtra` (`LSUIElement`) + full **Dashboard** window with minimal RAM footprint.
- **Bilingual UI (中文 / English)**: Instant language switching (`中文` / `EN` / `System`) across both the menu bar popover and dashboard window.
- **Sortable Node Dashboard**: View node status, protocol, UDP support, latency (`ms`), Cloudflare download throughput, live per-node speed, and active connection counts. Click any column header to sort, search/filter, refresh, or switch nodes.
- **Profiles, Remote Subscriptions & Built-in YAML Editor**: Import local YAML files or remote subscription URLs (with `Subscription-Userinfo` traffic/expiry parsing & one-click updates), and edit YAML directly in-app with automatic `mihomo -t` validation before saving.
- **Visual Custom Override Rules & Bypass Domains**: Add, toggle, reorder, and apply top-priority custom rules (`DOMAIN`, `DOMAIN-SUFFIX`, `DOMAIN-KEYWORD`, `IP-CIDR`, `PROCESS-NAME`) stored independently in `~/.liteproxy/user-rules.json` so they are never overwritten by subscription updates — plus editable macOS System Proxy bypass domains.
- **Live Connections Monitor**: Inspect active connections (host, matched rule, node chain, traffic, process), close connections, or right-click any host to add a `DIRECT` / `Proxy` / `REJECT` rule in one click.
- **IP Clean Score & Streaming/AI Unlock Test**: Concurrent exit IP (`ipinfo.io`), **IP Clean Score (0–100)** via `ipapi.is` (Residential/ISP vs. Hosting/DC, VPN/Proxy/Tor/Abuser risk signals, ASN), and unlock checks for ChatGPT, Claude, Gemini, Netflix, YouTube, Disney+, and TikTok.
- **System Proxy, Tailscale-Safe TUN & Developer Ergonomics**: One-click macOS System Proxy and privileged TUN mode with Tailscale exclusion (`100.64.0.0/10`, `*.ts.net`), state persistence, Launch at Login (`SMAppService`), optional menu bar live speed, and one-click terminal proxy env copy.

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
