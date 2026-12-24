# Bob Add-on Automated Tests

This directory contains static checks and Docker-based end-to-end integration/security tests for the Bob Home Assistant add-on.

## Running the Suite

From the repository root (requires `docker`, `python3`, `jq`, and `bash`; `ruby` is optional for YAML syntax validation):

```sh
bash bob/tests/run_tests.sh
```

Set `KEEP_IMAGE=1` to keep the built test image for debugging:

```sh
KEEP_IMAGE=1 bash bob/tests/run_tests.sh
```

## What Is Tested

### Static checks (`run_tests.sh`)
- `bash -n` syntax check on all shell scripts under `bob/rootfs/` (including `cont-init.d` and `services.d/*/run`).
- Python AST parse check on `bob-mcp-http.py` (without creating `__pycache__`).
- YAML parse check (when `ruby` is installed) on `config.yaml` and `translations/en.yaml`.
- JSON validation on `updater.json` with `jq`.
- Assertion that `8420/tcp: null` is set by default in `bob/config.yaml`, deprecated `bob/build.yaml` is absent, and `bob/Dockerfile` pins `FROM docker.io/library/debian:bookworm-slim` (verified with `--build-arg BUILD_FROM=ghcr.io/home-assistant/amd64-base:latest`).
- PNG dimension check (`logo.png` 512×512, `icon.png` 192×192).

### Container end-to-end tests (`test_addon.py`)
- **`DefaultConfigTests`** (default options, random published host ports):
  - Starter scene, examples, and skills are seeded.
  - Auto-generated `/config/mcp_api_key.txt` exists (`root:root`, `0600`), is unreadable by `bob`, and startup logs mention `Generated`.
  - Ingress (`8099`) rejects direct connections with `403`.
  - Live preview serves `/state`, valid `glTF` from `/model.glb`, and path-traced PNG via `POST /render` (`202` → `render.png`).
  - `Sec-Fetch-Site: cross-site` returns `403` on `/render`, `/state`, `/model.glb`, `/events`, `/render.png`, while `/` returns `200`.
  - `/health` returns `200` without leaking the API key.
  - Missing/invalid auth returns `401` on `POST /mcp`, `DELETE /mcp`, `GET /sse`, and `GET /sse?api_key=wrong`.
  - Unknown `/messages?session_id=...` returns `404`/`401`.
  - Foreign `Origin` header returns `403`; `POST` with `Content-Type: text/plain` returns `415`; `HEAD /sse` returns `405`.
  - Full Streamable HTTP MCP flow with Bearer token (`initialize` + `Mcp-Session-Id`, `tools/list` with 5 tools, `spec`, `eval` creating `test_box.glb`, `render` returning image content, `DELETE /mcp` `204`).
  - Full legacy HTTP+SSE flow via `?api_key=` with `POST /messages` authorized solely by `session_id`.
  - `bob-live.py`, `bob-mcp-http.py`, `bob-mcp.py`, and Nginx worker run as user `bob`.
  - Secret isolation: reading `/proc/<pid>/environ` as `bob` confirms `BOB_MCP_API_KEY`, `SUPERVISOR_TOKEN`, `HASSIO_TOKEN`, `mcp_api_key`, and the key value are absent from `bob-mcp.py` and `bob-live.py`; `/run/bob-env` is `700` root with `600` files, and `runtime.env` omits the key.
  - The image's configured `HEALTHCHECK` command passes when executed inside the container.
  - Restart preserves the generated API key; `docker stop` exits with code `0`.
- **`ExplicitKeyTests`**:
  - Explicit `mcp_api_key` and `enable_live_preview: false`: no key file generated, explicit key accepted, wrong key rejected (`401`), port `8420` returns `503`, and no `bob-live` process runs.
- **`InputValidationTests`**:
  - Rejects `work_dir` values `/etc`, `/share`, `/config`, `/config/work space`; `live_script` values `../../../etc/passwd.pipe`, `/etc/x.pipe`; and equal internal ports. Verifies expected log message, no `/run/bob-env/runtime.env`, `/etc` remains root-owned, and MCP `/health` is not serving.
- **`SymlinkHardeningTests`**:
  - Pre-populates dangling/sensitive symlinks (`/config/examples/teapot.pipe -> /etc/root_created_teapot.pipe`, `/config/skills/bob -> /etc/bob_skills_dir`, `/config/workspace/link_to_shadow -> /etc/shadow`, owned by `1000:1000`). Verifies none of the target files/dirs are created, `/etc/shadow` stays `root:shadow`, and live preview `/state` still works.
