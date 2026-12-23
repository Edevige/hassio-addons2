# Security Policy & Threat Model

This document describes the threat model, security findings addressed during hardening, residual risks, and vulnerability reporting for the Bob Home Assistant add-on.

## Threat Model

The add-on runs three supervised services inside a Debian container behind Nginx:

- **`bob-live`** (`127.0.0.1:18420`): WebGL2 live preview and path-tracer, reachable via Home Assistant Ingress (`8099`, Supervisor-only) and optionally direct port `8420`.
- **`bob-mcp-http.py`** (`127.0.0.1:18421`): HTTP/SSE bridge around Bob's stdio MCP server (`bob-mcp.py`), reachable on port `8421`.
- **`nginx`**: Edge reverse proxy terminating optional TLS, restricting Ingress to `172.30.32.2`, applying CSRF checks, and avoiding query-string logging (`$uri` instead of `$request_uri`).

Because MCP tools (`eval`, `render`, `live_preview`) can read and write files inside Bob's workspace and execute Bob scenes, the primary threats are:

1. **Unauthenticated LAN access** to MCP endpoints or the live preview API.
2. **Browser-based CSRF / DNS rebinding** targeting `bob-mcp` or `bob-live` from malicious web pages.
3. **Secret leakage** (MCP API key, `SUPERVISOR_TOKEN`, `HASSIO_TOKEN`) into logs, `/health`, runtime environment files, or child Bob processes.
4. **Privilege escalation via symlink or path injection** when root initialization scripts touch user-writable directories under `/config`, `/share`, or `/media`.
5. **Malformed configuration values** causing shell injection or overly broad `chown -R` operations.

## Findings & Mitigations

| # | Finding | Mitigation |
| --- | --- | --- |
| 1 | **MCP unauthenticated by default on LAN port `8421`** — `eval`, `render`, and `live_preview` could read/write files as `bob` with no token configured. | Authentication is now mandatory. `bob-mcp-http.py` refuses to start if `BOB_MCP_API_KEY` is empty. When `mcp_api_key` is omitted, `20-bob_init.sh` generates a 256-bit random key (`secrets.token_urlsafe(32)`), persists it at `/config/mcp_api_key.txt` (`root:root`, `0600`, refusing symlinks), and reuses it across restarts. User keys shorter than 16 characters log a warning. |
| 2 | **Home Assistant MCP Client cannot send custom HTTP headers** — requiring only `Authorization: Bearer` broke native HA MCP SSE integration. | `/mcp` and `/sse` also accept `?api_key=<key>` using constant-time `hmac.compare_digest` (Bearer header takes precedence if present). `/messages` authorizes via possession of an active 192-bit `session_id` (`secrets.token_urlsafe(24)`) or a valid Bearer token; unknown session IDs return `404`. Nginx access logs record `$uri` (never query strings) so `?api_key=` is not logged. |
| 3 | **Browser CSRF / DNS rebinding against MCP** — browsers could send cross-origin requests or open SSE streams via `HEAD`. | Requests carrying an `Origin` header are rejected with `403` unless listed in `mcp_allowed_origins` (`BOB_MCP_ALLOWED_ORIGINS`). `POST` requests to `/mcp` and `/messages` require `Content-Type: application/json` (`415` otherwise). `HEAD` is allowed only on `/health`; all other paths return `405`. |
| 4 | **Nginx header rewriting neutralized `bob-live` CSRF checks** — rewriting `Host`/`Origin`/`Sec-Fetch-Site` masked cross-site browser requests on port `8420`. | `30-nginx_config.sh` rejects requests with `Sec-Fetch-Site: cross-site` (`403`) on `= /events`, `= /render`, and `~ ^/(state|model\.glb|render\.png)$`. The HTML entry page (`/`) remains accessible. |
| 5 | **Unauthenticated live preview exposed on LAN port `8420`** — direct port `8420` bypassed Home Assistant authentication by default. | `8420/tcp` is now `null` (disabled) by default in `config.yaml`. Home Assistant Ingress (`8099`, restricted to `172.30.32.2`) is the primary UI. Direct port `8420` can be opted into explicitly in add-on network settings. |
| 6 | **Root file operations on `bob`-controlled paths (symlink attacks)** — `chown -R` and seeding as `root` could follow symlinks to modify or create files outside Bob's directories. | `20-bob_init.sh` uses `chown -hR` (no symlink dereference), skips symlinked target directories, creates missing `/config/home`, `work_dir`, `/config/examples`, and `/config/skills` with `install -d -o bob -g bob` only when neither path nor symlink exists, and runs starter scene / example / skill seeding via `gosu bob` with non-fatal warnings. |
| 7 | **`work_dir` set to top-level mount roots or unsafe characters** — `/config`, `/share`, or `/media` would `chown` all files (including `/config/config.yaml`, which `01-config_yaml.sh` sources as root); arbitrary characters could affect `runtime.env` sourced by `dash`. | `20-bob_init.sh` validates `work_dir` and `live_script` against `^[A-Za-z0-9._/-]+$`, validates `mcp_allowed_origins` against `^[A-Za-z0-9.:/,_-]*$`, and rejects exact `/config`, `/share`, and `/media` roots before creating directories, changing ownership, or writing `/run/bob-env/runtime.env`. |
| 8 | **`ENV HOME=/config/home` caused root startup scripts to write `bob`-owned `.bashrc`** — alexbelgium `00-global_var` / `01-config_yaml` execute as `root` and append to `$HOME/.bashrc`. | `Dockerfile` sets `ENV HOME=/root`. Both `bob-live/run` and `bob-mcp/run` explicitly set `HOME=/config/home` only for the unprivileged `bob` processes. |

## Additional Protections

- **Secret isolation:** `BOB_MCP_API_KEY` is written only to `/run/bob-env/mcp-secret.env` (`root:root`, `0600` inside `/run/bob-env` mode `0700`) and never to `runtime.env`. `SUPERVISOR_TOKEN`, `HASSIO_TOKEN`, `mcp_api_key`, and `BOB_MCP_API_KEY` are stripped before spawning `bob-live.py` and child `bob-mcp.py` processes.
- **Healthcheck hygiene:** `GET /health` returns only service status, `bob_version`, and `auth_required: true` — never the API key.
- **Pinned upstream artifacts:** Bob `v1.1.1` source tarball, `bob-linux-x86_64` binary, and `bashio v0.19.0` are verified by SHA-256 during image build.

## Residual Risks

- **Unpinned template scripts:** In accordance with `alexbelgium/hassio-addons` conventions, `ha_automodules.sh`, `ha_autoapps.sh`, `ha_entrypoint.sh`, and `bashio-standalone.sh` are fetched from `master` at build time rather than pinned by commit hash or checksum.
- **No rate limiting:** Heavy concurrent requests to `/render` or MCP `render` tools are not rate-limited and can consume significant CPU/memory on constrained hosts.
- **Shared writable scope for `bob`:** The unprivileged `bob` user can read and write `/config/workspace`, `/config/home`, `/config/examples`, `/config/skills`, and the configured `work_dir` (and mounted `/share`/`/media` subdirectories if configured).
- **Plain HTTP by default:** Traffic on ports `8421` (and `8420` if enabled) is unencrypted unless `ssl: true` is configured with valid certificates under `/ssl`. Without TLS, API keys sent via Bearer header or `?api_key=` traverse the LAN in cleartext.
- **Non-fatal `cont-init.d` exits:** Under `ha_entrypoint.sh`, `bashio::exit.nok` during `20-bob_init.sh` skips writing `/run/bob-env/runtime.env` and leaves `bob-live`/`bob-mcp` disabled rather than terminating the container immediately.

## Reporting a Vulnerability

Please report security issues privately or via GitHub Issues on [Edevige/hassio-addons2](https://github.com/Edevige/hassio-addons2/issues) (avoid posting live API keys or sensitive Home Assistant logs).
