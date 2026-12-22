# Home Assistant Add-on: OpenMausBot

Self-hosted [OpenMausBot](https://github.com/milind-soni/OpenMausBot) AI agent team server wrapped using [alexbelgium/hassio-addons](https://github.com/alexbelgium/hassio-addons) templates.

## Features

- Runs the official multi-architecture OpenMausBot server image (`amd64` and `aarch64`) as the non-root `maus` user under `tini -s`.
- Preserves OpenMausBot's loopback and Unix-socket security model behind an integrated Nginx edge reverse proxy with full WebSocket, SSE (unbuffered), and large backup import support.
- Customizable exposed host ports (`8080`, opt-in webhook-only `8801`, opt-in LAN harness `8799`) and internal loopback ports (`internal_port`, `webhook_port`).
- Optional built-in SSL/TLS termination from `/ssl`, plus safe `trusted_proxy_cidrs` / `https_host` support for external reverse proxies (Caddy, Nginx Proxy Manager, Cloudflare Tunnel, Tailscale).
- Full coverage of OpenMausBot self-hosting environment settings (pairing, email sign-in, SMTP, phone relay, loopback trust, bot-box sandbox, safety floor, workspace API keys, engine CLI pre-installation, workspace limits, usage caps, loop guard, stall timeouts, routine guardrails, privacy flags, feature overrides).
- Five ways to import settings and backups: `.env` file, `config.json` (`merge` / `replace` / `if_missing`), `license.key`, team package (`team apply`), Web UI `.ombbackup` restore, and alexbelgium `env_vars` / `/config/config.yaml`.
- Persistent storage in `/config` (`addon_config`), keeping OpenMausBot data (`/config/.openmausbot`), engine logins (`/config/home/.claude`, `/config/home/.codex`), and npm-installed engine CLIs (`/config/.openmausbot/tools/npm`) across updates, while keeping `/config` and `/config/import` root-owned.

## Quick Start

1. Add `https://github.com/Edevige/hassio-addons2` to your Home Assistant Add-on Store repositories.
2. Install **OpenMausBot** and click **Start**.
3. Open the add-on **Log** tab to grab the auto-generated pairing link and code (printed on first start).
4. Open `http://<home-assistant-ip>:8080` (or paste the pairing link into the MausBot desktop/mobile app under **＋ → Connect to another computer**).
5. See [DOCS.md](DOCS.md) for the complete option reference, reverse proxy configuration, importing settings, CLI usage, and backup guidance.

> **Why no Home Assistant Ingress?** OpenMausBot's web frontend uses root-relative paths (`/api/...`, `/pair`, `/assets/...`) and strict same-origin `Path=/` session cookies, so it cannot be mounted under an Ingress sub-path. Use port `8080` (remappable in the add-on Network configuration) or put your own HTTPS reverse proxy in front.
