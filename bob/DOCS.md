# Bob Add-on Documentation

This add-on packages [Bob](https://github.com/Bndrwe/bob) (`v1.1.1`) using [alexbelgium/hassio-addons](https://github.com/alexbelgium/hassio-addons) templates with three supervised services running as the non-root `bob` user behind Nginx:

1. **`bob-live`** — Interactive WebGL2 Live 3D Preview and on-demand path tracer (`127.0.0.1:18420`), exposed via **Home Assistant Ingress** (`8099`) and optionally direct port **`8420`**.
2. **`bob-mcp`** — Zero-dependency HTTP/SSE bridge wrapping unmodified upstream `bob-mcp.py` (`127.0.0.1:18421`), exposed on port **`8421`**.
3. **`nginx`** — Reverse proxy handling Ingress restriction, optional SSL/TLS termination, CSRF checks, non-query-string logging, and unbuffered SSE streaming.

## Ports & Endpoints

| Port | Service | Default | Description |
| --- | --- | --- | --- |
| `8099` (internal) | Ingress | Enabled | Home Assistant sidebar panel (**Bob 3D**). Restricted to Supervisor IP `172.30.32.2`. Plain HTTP. |
| `8420/tcp` | Live 3D Preview | **Disabled** (`null`) | Optional direct browser access to `bob-live` (supports `ssl: true`). Map a host port in add-on settings to enable. |
| `8421/tcp` | MCP Server | Enabled | `POST/DELETE /mcp` (Streamable HTTP), `GET /sse` + `POST /messages` (legacy HTTP+SSE), `GET /health` (unauthenticated). **API key required.** |

## Configuration Options

| Option | Default | Description |
| --- | --- | --- |
| `enable_live_preview` | `true` | Enable the `bob-live` server for Ingress (and port `8420` if mapped). |
| `live_script` | `scene.pipe` | `.pipe` script watched by `bob-live` (relative to `work_dir` or an absolute path inside `/config`, `/share`, or `/media`). Allowed characters: `A-Z a-z 0-9 . _ / -`. Created from a starter machined plate scene if missing. |
| `work_dir` | `/config/workspace` | Default working directory for scripts, exports (`.glb`, `.stl`, `.obj`, `.3mf`), renders, and textures. Must be a **subdirectory** of `/config`, `/share`, or `/media` (top-level roots are rejected). Allowed characters: `A-Z a-z 0-9 . _ / -`. |
| `seed_examples` | `true` | On startup, copy upstream examples to `/config/examples` and agent skill files to `/config/skills/bob` as `bob` without overwriting existing files. |
| `enable_mcp` | `true` | Enable the MCP HTTP/SSE bridge on port `8421`. |
| `mcp_api_key` | *(auto-generated)* | API key required on `/mcp` and `/sse`. If left empty, a random 256-bit key is auto-generated on first start and saved to `/config/mcp_api_key.txt` (`root:root`, mode `0600`), then reused across restarts. Keys shorter than 16 characters log a warning. `/health` remains unauthenticated. |
| `mcp_allowed_origins` | *(empty)* | Optional comma-separated allow-list of browser `Origin` values permitted to call MCP endpoints (e.g., `https://ha.example.com`). Requests with any other `Origin` header receive HTTP `403`. Non-browser clients without an `Origin` header are allowed. |
| `mcp_timeout` | *(unset)* | Optional override for `BOB_MCP_TIMEOUT` (`10`–`7200` seconds). Leave unset to preserve Bob's defaults (`120s` for `eval`/`inspect`, `900s` for `render`). |
| `live_internal_port` | `18420` | Internal loopback port for `bob-live`. |
| `mcp_internal_port` | `18421` | Internal loopback port for `bob-mcp-http`. |
| `ssl` | `false` | Enable HTTPS (TLS 1.2/1.3) on direct ports `8420` and `8421` using `/ssl`. |
| `certfile` | `fullchain.pem` | Certificate file inside `/ssl`. |
| `keyfile` | `privkey.pem` | Private key file inside `/ssl`. |
| `TZ` | *(unset)* | Optional timezone (e.g., `Europe/Rome`). |
| `PUID` / `PGID` | *(unset)* | Optional UID/GID override for the non-root `bob` user. |
| `env_vars` | `[]` | Extra environment variables (`alexbelgium` template format). `/config/config.yaml` is also supported via `01-config_yaml.sh`. |

## Finding Your MCP API Key

If you left `mcp_api_key` empty, the add-on automatically generates a strong key on first startup and writes it to `/config/mcp_api_key.txt` (root-only, mode `0600`). To read it from the Home Assistant host / SSH add-on:

```sh
docker exec addon_<repo_hash>_bob cat /config/mcp_api_key.txt
```

The add-on logs `Generated MCP API key; stored in /config/mcp_api_key.txt` once when the file is created. To rotate the key, delete `/config/mcp_api_key.txt` and restart the add-on (or set `mcp_api_key` explicitly in add-on configuration).

## Enabling Direct Port `8420`

Home Assistant Ingress (**Bob 3D** sidebar panel) is the recommended, authenticated way to access Live 3D Preview, so direct port `8420/tcp` is disabled (`null`) by default. To expose it directly on your LAN:

1. Open the add-on's **Configuration → Network** section in Home Assistant.
2. Enter `8420` for `8420/tcp` (consider also enabling `ssl: true`).
3. Save and restart the add-on.

## Connecting MCP Clients

### Home Assistant MCP Client Integration

Home Assistant's built-in MCP Client integration does not support custom `Authorization` headers, so pass your key using the `?api_key=` query parameter:

1. Go to **Settings → Devices & Services → Add Integration → Model Context Protocol**.
2. Enter the SSE URL:

   ```text
   http://<home-assistant-ip>:8421/sse?api_key=<your-mcp-api-key>
   ```

   Use `https://` if `ssl: true` is enabled (recommended so the key is encrypted in transit).
3. Nginx access logs record only `$uri` (without query strings), so the key is not written to logs.
4. Follow-up `POST /messages?session_id=...` requests are authorized automatically by the active 192-bit session ID.

### Streamable HTTP Clients (Claude, Cursor, OpenMausBot, etc.)

Point your client to:

```text
http://<home-assistant-ip>:8421/mcp
```

Send your API key in the `Authorization` header (and `Content-Type: application/json`):

```text
Authorization: Bearer <your-mcp-api-key>
```

If you call MCP endpoints from a browser-based client, add its origin (e.g., `https://ha.example.com`) to `mcp_allowed_origins`.

### Exposed MCP Tools

- `spec` — Bob's language reference (`materials`, `scene`, `anim`, `rig`, `sculta`, `cli`, `all`).
- `eval` — Evaluate a `.pipe` script (or batch of scripts/variants), check watertightness/volume/warnings, and optionally export `.glb`, `.stl`, `.obj`, or `.3mf` files.
- `render` — Path trace a script to `.png`, `.gif`, or `.y4m` and return preview images.
- `live_preview` — Start/update a live preview file (`.pipe`).
- `inspect` — Inspect an existing `.stl` or `.obj` mesh.

## Editing `scene.pipe` & File Access

Files live under `/config` (mapped to `addon_config`), with `/share` and `/media` also mounted read-write:

- Starter live scene: `/config/workspace/scene.pipe`
- Upstream examples: `/config/examples/` (when `seed_examples: true`)
- Agent skill docs: `/config/skills/bob/SKILL.md` and `scenes.md`

Edit `/config/workspace/scene.pipe` using File Editor, Samba, VS Code, or an AI agent via MCP — `bob-live` automatically rebuilds and pushes updates over SSE to Ingress (and port `8420` if enabled).

## Security Notes

See [SECURITY.md](SECURITY.md) for the full threat model, findings, mitigations, and residual risks. Summary:

- Authentication is **always required** on `/mcp` and `/sse` (auto-generated key if unset).
- `BOB_MCP_API_KEY`, `SUPERVISOR_TOKEN`, and `HASSIO_TOKEN` are stripped from child `bob-mcp.py` and `bob-live.py` processes and never stored in `/run/bob-env/runtime.env`.
- Browser CSRF protection enforces `mcp_allowed_origins` (`403`), `Content-Type: application/json` (`415`), `Sec-Fetch-Site: cross-site` rejection (`403`) on `bob-live` endpoints (`/events`, `/render`, `/state`, `/model.glb`, `/render.png`), and disables direct port `8420` by default.
- Initialization avoids following symlinks as `root` and rejects top-level `/config`, `/share`, and `/media` as `work_dir`.

## CLI Usage

Run Bob directly inside the container:

```sh
docker exec -it -u bob addon_<repo_hash>_bob bob version
docker exec -it -u bob addon_<repo_hash>_bob bob eval --out /config/workspace/plate.glb /config/workspace/scene.pipe
```

Additional upstream helper scripts are installed at `/usr/local/lib/bob/tools/` (`glb_uv.py`, `totex.py`, `bob_cad.py`, `srgb_convert.py`, `blender/bob_import.py`).

## Testing

Automated static and end-to-end Docker tests live under `bob/tests/`. Run the full suite from the repository root:

```sh
bash bob/tests/run_tests.sh
```

See [tests/README.md](tests/README.md) for what is covered and available environment variables (`KEEP_IMAGE=1`, etc.).

## Architecture Note (`x86-64-v3` / `aarch64`)

Bob's compiler (Rattle) currently targets x86-64 Linux only, and the upstream `v1.1.1` binary requires **`x86-64-v3` (AVX2, FMA, and BMI2)** instructions.

- On `amd64` hosts that expose AVX2/FMA/BMI2, `bob` runs natively.
- On **`aarch64`** hosts (such as Raspberry Pi or Home Assistant Yellow/Green) **and `amd64` hosts/VMs without AVX2/FMA/BMI2** (e.g., default Proxmox/KVM `kvm64` or `x86-64-v2` virtual CPUs, or older Celeron/Core CPUs), the add-on automatically runs the verified `bob-linux-x86_64` binary through `qemu-x86_64 -cpu max` (`qemu-user`), preventing `SIGILL` (exit code `132`).
- The `/usr/local/bin/bob` wrapper detects CPU flags at runtime, so if you later enable `host` CPU pass-through in your VM (e.g., Proxmox/KVM) on a physical CPU supporting AVX2/FMA/BMI2, Bob automatically switches to native speed without rebuilding.
- Modeling remains fast under emulation, while heavy path-traced renders will be slower than native execution.
