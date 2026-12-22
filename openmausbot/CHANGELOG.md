# Changelog

## 0.1.213

- Initial release of the OpenMausBot Home Assistant add-on based on `alexbelgium/hassio-addons` templates and `ghcr.io/milind-soni/openmausbot:v0.1.213` (`amd64` and `aarch64`).
- Added Nginx edge proxy on port `8080` (Web UI, API, SSE, WebSockets, `/hooks/*`) and opt-in dedicated webhook-only port `8801` plus opt-in direct LAN port `8799`.
- Added configurable internal ports (`internal_port`, `webhook_port`), SSL/TLS termination, and `trusted_proxy_cidrs` / `https_host` forwarding protection.
- Added full self-hosting option schema covering pairing, email sign-in/SMTP, phone relay, loopback trust, sandbox, safety floor, workspace API keys, engine CLI pre-installation, limits, usage caps, loop guard, timeouts, routine guardrails, privacy flags, and feature switches.
- Added settings import support for `.env` files, `config.json` (`merge` / `replace` / `if_missing` with backups and SHA-256 idempotency), `license.key`, team packages (`team apply`), Web UI `.ombbackup` restores, and `env_vars` / `/config/config.yaml`.
- Security hardening: removed `hassio_api`, pinned `bashio v0.19.0` SHA-256, dropped Nginx workers to `maus`, isolated `HOME` to `/config/home` while keeping `/config`, `/config/import`, and `/run/openmausbot-env` root-owned, hardened `is_locked_var()` and symlink-safe imports via `gosu maus`, stripped `SUPERVISOR_TOKEN` and raw secret options before exec, tightened SSL path validation/ciphers and platform-admin route blocking, validated `pairing_ttl` (default `15m`), and ran post-start tasks as `maus` with `env -i`.
