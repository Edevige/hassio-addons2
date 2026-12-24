# Changelog

## 1.1.1.2

- Fixed `SIGILL` (exit code `132`) on `amd64` hosts/VMs lacking `x86-64-v3` instructions (AVX2/FMA/BMI2) by installing `qemu-user` when native execution is unavailable and wrapping `/usr/local/bin/bob` with runtime auto-detection (native when supported, otherwise `qemu-x86_64 -cpu max`).
- Logged `exec_mode=native|qemu-x86_64` at startup in `20-bob_init.sh`, with a VM `host` CPU pass-through tip when emulating on `x86_64`.

## 1.1.1.1

- Removed deprecated `bob/build.yaml` and pinned `FROM docker.io/library/debian:bookworm-slim` directly in `bob/Dockerfile` to fix the Home Assistant Supervisor build failure (`groupadd: not found` under Alpine fallback).

## 1.1.1

- Initial release of the Bob Home Assistant add-on based on `alexbelgium/hassio-addons` templates and `Bndrwe/bob` `v1.1.1` (SHA-256 verified binary and source archive).
- Added native `amd64` execution and `aarch64` support via `qemu-user` (`qemu-x86_64`).
- Added `bob-live` WebGL2 Live 3D Preview integrated into Home Assistant Ingress (`8099`) and optional direct port `8420` (disabled by default; `null`).
- Added zero-dependency `bob-mcp-http.py` bridge on port `8421` exposing Streamable HTTP (`/mcp`), legacy HTTP+SSE (`/sse`, `/messages`), unauthenticated `/health`, mandatory API key auth (`Authorization: Bearer` or `?api_key=`, auto-generated at `/config/mcp_api_key.txt` if omitted), `mcp_allowed_origins` CSRF protection, and `Content-Type: application/json` enforcement.
- Added optional SSL/TLS termination from `/ssl` on ports `8420` and `8421`, plus workspace seeding for `scene.pipe`, upstream `examples/`, and `skills/bob/` running as `bob`.
- Security hardening: non-root `bob` user, `ENV HOME=/root` so root startup templates never touch `bob`-owned `.bashrc`, root-owned `/run/bob-env` (`0600`) with isolated secret env file, stripped `SUPERVISOR_TOKEN` / `HASSIO_TOKEN` / `BOB_MCP_API_KEY` from child processes, Supervisor-only Ingress access, cross-site (`Sec-Fetch-Site: cross-site`) rejection on `bob-live` endpoints (`/events`, `/render`, `/state`, `/model.glb`, `/render.png`), `HEAD` restricted to `/health`, symlink-safe initialization (`chown -hR`, `install -d`, `gosu bob` seeding), and strict `work_dir` / `live_script` validation rejecting top-level mount roots and unsafe characters.
- Added `SECURITY.md` and automated static + Docker end-to-end tests in `bob/tests/`.
