# OpenMausBot Add-on Documentation

## Installation

1. Add `https://github.com/Edevige/hassio-addons2` as a custom repository in Home Assistant (**Settings → Add-ons → Add-on Store → ⋮ → Repositories**).
2. Find **OpenMausBot** in the store and click **Install**.
3. Configure any desired ports or options (see below) and click **Start**.
4. Open the **Log** tab to retrieve your one-time pairing code and link.

> **Architecture support:** `amd64` and `aarch64` (built from `ghcr.io/milind-soni/openmausbot:v0.1.213`).

## First-Time Pairing

On first start (when `pairing_mode` is `first_start` and no paired sessions exist), the add-on automatically runs `openmausbot pair` and prints the pairing code, URL, and QR code in the add-on logs.

- Open the printed link in your browser, or navigate to `http://<host>:8080/pair` and enter the code.
- In the MausBot desktop app, choose **＋ → Connect to another computer** and paste the link.
- For mobile apps, set `pairing_phone` to `ios` or `android` to emit a chat-and-approvals-only QR code, or run the CLI inside the container:

```bash
docker exec -it addon_openmausbot gosu maus openmausbot pair --label "My Phone" --phone ios
```

*(Note: under `loopback_trust: service`, CLI pairing is refused by design; use email sign-in or pair from Settings as an admin.)*

## Ports & Networking

The add-on keeps OpenMausBot bound to `127.0.0.1` inside the container and fronts it via Nginx over Unix sockets (`/run/openmausbot/http.sock` and `/run/openmausbot/hooks.sock`):

| Container Port | Default Host Port | Purpose |
| --- | --- | --- |
| `8080/tcp` | `8080` | Primary Nginx edge: Web UI, API, SSE, WebSockets, and `/hooks/*`. Blocks `/api/bots/:id/bot-api/platform` unless `allow_platform_admin: true`. |
| `8801/tcp` | *(disabled)* | Opt-in dedicated webhook-only port exposing **only** `/hooks/*` and `/health` (map e.g. to host `8800`). All other paths return `404`. |
| `8799/tcp` | *(disabled)* | Opt-in direct harness listener (only reachable when `lan_access: true` / `OMB_LAN=1`; accepts private IPv4 peers only). |

Inside the container, you can also remap OpenMausBot's internal loopback ports with `internal_port` (default `8799`) and `webhook_port` (default `8800`). Neither may collide with `8080`, `8801`, or each other.

### SSL / TLS on the Add-on Edge

1. Place your certificate and private key in Home Assistant's `/ssl` folder (e.g. `fullchain.pem` and `privkey.pem`).
2. Set `ssl: true`, `certfile`, and `keyfile`.
3. Set `public_url` to `https://your-domain:8080` (or your external port).

Both ports `8080` and `8801` will terminate TLS 1.2/1.3 with HTTP/2.

### External Reverse Proxy (Caddy, Nginx Proxy Manager, Cloudflare Tunnel, Tailscale)

1. Point your proxy at `http://<home-assistant-ip>:8080` (and optionally `/hooks/*` at the mapped `8801` port).
2. Forward the original `Host`, set `X-Forwarded-For` and `X-Forwarded-Proto`, support WebSockets, and disable response buffering for Server-Sent Events (`proxy_buffering off` / `flush_interval -1`).
3. Set `trusted_proxy_cidrs` to the IP/CIDR of your proxy (e.g. `172.30.32.0/23` or `192.168.1.50/32`).
   - When `trusted_proxy_cidrs` is **empty**, Nginx drops any client-supplied `X-Forwarded-For` and forces `X-Forwarded-Proto $scheme` to prevent header spoofing.
   - When `trusted_proxy_cidrs` is **set**, Nginx enables `ngx_http_realip_module` and only trusts `X-Forwarded-Proto` from those peers (optionally restricted to `https_host`).
4. Set `public_url` (e.g. `https://maus.example.com`) and optionally `webhook_public_url`.

## Importing Settings & Backups

All file import options accept paths inside `/config`, `/share`, or `/media` (paths outside those roots are rejected):

1. **`.env` file import (`import_env_file`)**: Parses `KEY=VALUE` lines (optional `export ` prefix, strips matching quotes, no shell evaluation). Locked container placement vars (`HOME`, `OMB_DATA_DIR`, `OMB_STATIC_DIR`, `OMB_DUCKDB_DIR`, `OMB_TUNNEL_SOCKET`, `OMB_WEBHOOK_SOCKET`, `OMB_SERVER_IMAGE`, `AGENT_BROWSER_EXECUTABLE_PATH`, `NODE_ENV`) are skipped. Explicit HA add-on options override imported `.env` values.
2. **`config.json` import (`import_config_json` + `import_config_mode`)**: Validates JSON object syntax and applies it to `/config/.openmausbot/config.json` using `merge` (default, deep-merges keys), `replace`, or `if_missing`. A timestamped `0600` backup (`config.json.bak.YYYYMMDD-HHMMSS`) is taken before overwriting/merging, and a SHA-256 marker (`.imported-config.sha256`) prevents re-applying an unchanged file on restart so changes made in the UI are preserved.
3. **License file import (`import_license_file`)**: Copies a valid `license.key` file to `/config/.openmausbot/license.key` with mode `0600`.
4. **Team package import (`import_team_file`)**: Runs `openmausbot team apply <file>` once the server is healthy (idempotent via `.imported-team.sha256`; requires `loopback_trust: owner`).
5. **Encrypted `.ombbackup` restore (Web UI)**: Open **Settings → Import & export → Import backup** in the web app. Nginx allows unlimited upload sizes (`client_max_body_size 0`) with unbuffered request streaming and 3600s timeouts to support large restores.
6. **alexbelgium `env_vars` & `/config/config.yaml`**: Supports arbitrary `env_vars` entries (including `!secret` references from Home Assistant's `secrets.yaml`) as well as alexbelgium's legacy `/config/config.yaml` injector.

## Configuration Reference

### Ports & Networking
- `internal_port` (`int`, default `8799`): Internal loopback harness port (`OMB_PORT`).
- `webhook_port` (`int`, default `8800`): Internal loopback webhook port (`OMB_WEBHOOK_PORT`).
- `server_name` (`str`, default `homeassistant-openmausbot`): Display name (`OMB_SERVER_NAME`).
- `public_url` (`str?`): External base URL for pairing links (`OMB_PUBLIC_URL`).
- `webhook_public_url` (`str?`): External base URL for webhook URLs (`OMB_WEBHOOK_PUBLIC_URL`, falls back to `public_url`).
- `public_ipv4` (`str?`): Public IPv4 display hint for custom domain setup (`OMB_PUBLIC_IPV4`).
- `lan_access` (`bool`, default `false`): Sets `OMB_LAN=1` (binds `0.0.0.0`, private IPv4 peers only).
- `https_host` (`str?`): Hostname allowed to claim HTTPS from `trusted_proxy_cidrs`.
- `trusted_proxy_cidrs` (`str?`): Trusted reverse proxy IP/CIDR list for `X-Forwarded-For`/`X-Forwarded-Proto`.
- `ssl`, `certfile`, `keyfile`: Built-in TLS termination using `/ssl/<certfile>` and `/ssl/<keyfile>`.
- `allow_platform_admin` (`bool`, default `false`): Allow `/api/bots/:id/bot-api/platform` on port `8080`.

### Pairing & Authentication
- `pairing_mode` (`first_start|always|off`, default `first_start`): Controls automatic pairing code printing in logs.
- `pairing_label` (`str`, default `Home Assistant`), `pairing_phone` (`none|ios|android`, default `none`), `pairing_ttl` (`str`, default `15m`).
- `signin_emails` (`OMB_SIGNIN_EMAILS`), `signin_member_emails` (`OMB_SIGNIN_MEMBER_EMAILS`): Email sign-in allow-lists (leave empty to manage in Web UI).
- `signin_smtp_url` (`OMB_SIGNIN_SMTP_URL`), `signin_smtp_from` (`OMB_SIGNIN_SMTP_FROM`): Custom SMTP for emailed sign-in codes.
- `phone_relay` (`OMB_PHONE_RELAY=1`): Enable MausBot Relay for encrypted phone pairing (run `openmausbot login --relay` first).
- `loopback_trust` (`owner|service`, default `owner`): Loopback trust model (`OMB_LOOPBACK_TRUST`).
- `slack_relay_token` (`OMB_SLACK_RELAY_TOKEN`), `installation_credential` (`OMB_INSTALLATION_CREDENTIAL`), `license_key` (`OMB_LICENSE_KEY`).

### Security & Sandbox
- `bot_box` (`default|on|off|required`): Bubblewrap sandbox setting (`OMB_BOT_BOX`).
- `safety_floor` (`bool`, default `false`): Blocks destructive shell commands even under Full access (`OMB_SAFETY_FLOOR=1`).

### Engines & Provider Keys
- `engines` (`str?`): Space- or comma-separated npm packages to pre-install persistently into `/config/.openmausbot/tools/npm` (e.g. `@anthropic-ai/claude-code @openai/codex`).
- `anthropic_api_key`, `anthropic_api_url`, `openai_api_key`, `openrouter_api_key`, `gemini_api_key`, `groq_api_key`, `deepseek_api_key`, `minimax_api_key`, `meta_api_key` -> mapped to `OMB_*`.

### Import & Maintenance
- `import_env_file`, `import_config_json`, `import_config_mode` (`merge|replace|if_missing`), `import_license_file`, `import_team_file`.
- `run_doctor_on_start` (`off|check|fix`, default `off`): Runs `openmausbot doctor --data [--fix]` before starting.

### Workspace Limits, Usage Caps & Concurrency
- `max_workspace_bots` (`100`–`10000`), `attachments_max_bytes`, `bot_memory_max_mb` (MB, `auto`, or `off`), `turns_max_running`, `browser_max_running`, `session_idle_ms`, `decision_retention_days` (`1`–`3650`).
- `usage_cap_daily_usd`, `usage_cap_monthly_usd`, `usage_cap_daily_tokens`, `usage_cap_monthly_tokens`, `usage_cap_stops` (`default|unattended|everything`).

### Loop Guard, Timeouts & Unattended Guardrails
- `loop_guard` (`bool`), `loop_guard_stop_at` (`2`–`1000`), `loop_guard_unattended_stop_at` (`2`–`1000` or `off`).
- `turn_stall_ms`, `tool_stall_ms`, `routine_run_limit_hours` (`1`–`24`), `routine_goal_run_limit_hours` (`1`–`24`), `routine_failures_before_spacing`, `routine_failure_spacing_ms`, `routine_failure_spacing_max_ms`, `startup_routine_gap_ms`.
- `unattended_turn_max_ms`, `unattended_turn_max_requests`, `unattended_turn_max_denials`, `handoff_max_failures`, `handoff_max_turns`, `chief_incident_turns_per_hour`.

### Privacy, Updates & Feature Switches
- `update_channel` (`stable|newest`), `quota_switch` (`bool`, default `true`), `ai_checks` (`bool`, default `true`), `off_the_grid` (`bool`), `telemetry` (`bool`, default `true`), `daily_checkin` (`bool`, default `true`), `disable_announcements` (`bool`), `disable_model_manifest_fetch` (`bool`).
- `agents_tool_bridge`, `acp_plan_lines`, `phone_push` (`default|on|off`).

### System & Custom Environment Variables
- `TZ`: Container timezone (e.g. `Europe/Rome`).
- `PUID` / `PGID`: Optional non-zero UID/GID for the `maus` user (UID/GID `0` is ignored so OpenMausBot never runs as root).
- `env_vars`: Arbitrary `{ name, value }` pairs exported into the server environment (supports `!secret`).

## CLI Commands

Run CLI commands as the `maus` user (the `openmausbot` wrapper automatically loads `/run/openmausbot-env/cli.env` with `HOME=/config/home`, `OMB_DATA_DIR=/config/.openmausbot`, and the configured ports):

```bash
docker exec -it addon_openmausbot gosu maus openmausbot status
docker exec -it addon_openmausbot gosu maus openmausbot pair --label "Laptop"
docker exec -it addon_openmausbot gosu maus openmausbot devices
docker exec -it addon_openmausbot gosu maus openmausbot doctor --data
docker exec -it addon_openmausbot gosu maus openmausbot config backups
docker exec -it addon_openmausbot gosu maus openmausbot login --relay
docker exec -it addon_openmausbot gosu maus claude
docker exec -it addon_openmausbot gosu maus codex login --device-auth
```

## Security

- **Least privilege**: `hassio_api` is disabled; OpenMausBot runs as the non-root `maus` user under `tini -s`, and Nginx worker processes also drop privileges to `maus`.
- **Root-owned separation**: `/config`, `/config/import`, and `/run/openmausbot-env` (`runtime.env` mode `0600`, `cli.env` mode `0644`) remain owned by `root:root`. The `maus` user only owns `/config/home`, `/config/.openmausbot`, and `/run/openmausbot` (sockets only).
- **Sensitive imports**: When bots run unboxed, place sensitive import files (`.env`, `config.json`, `license.key`, team files) in `/config/import/` (root-owned) rather than `/share`, and restrict `/share` access if it holds secrets from other add-ons.
- **Environment hygiene**: Dynamic-linker/shell variables (`LD_*`, `BASH_FUNC_*`, `PATH`, `IFS`, etc.) and Supervisor tokens are blocked from `.env` imports and stripped before launching OpenMausBot.
- **Edge protection**: SSL cert/key paths are verified inside `/ssl` with no traversal allowed, TLS 1.2/1.3 uses modern AEAD ciphers, and `/api/bots/:id/bot-api/platform` (case-insensitive, including subpaths) is blocked by default.

## Persistent Data & Backups

All persistent state lives under the add-on's `addon_config` folder (`/addon_configs/<prefix>_openmausbot/` on the host, `/config` inside the container):

- `/config/.openmausbot/` — conversations, bots, SQLite/DuckDB databases, `config.json`, `license.key`, attachments, routines, npm-installed engine CLIs (`tools/npm/`).
- `/config/home/` — `maus` home directory holding engine CLI logins and config homes (`.claude/`, `.codex/`, etc.).
- `/config/import/` — root-owned drop-in directory for import files.

Home Assistant backups automatically include `/config` while excluding `.openmausbot/cache/*`, `.npm/*`, and `home/.npm/*`. Stop the add-on before taking a raw filesystem backup so SQLite databases are captured consistently.
