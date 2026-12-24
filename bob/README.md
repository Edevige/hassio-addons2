# Home Assistant Add-on: Bob

[Bob](https://github.com/Bndrwe/bob) is a tiny, dependency-free 3D modeling, lighting, and path-traced rendering engine built for AI agents — packaged as a Home Assistant add-on using [alexbelgium/hassio-addons](https://github.com/alexbelgium/hassio-addons) templates.

## Features

- **Bob v1.1.1 CLI** (`bob`, `bob-live`, `bob-mcp`) verified by SHA-256 checksums, plus helper tools (`glb_uv.py`, `totex.py`, `bob_cad.py`, `srgb_convert.py`, Blender importer `bob_import.py`).
- **Live 3D Preview (`bob-live`)** integrated right inside **Home Assistant Ingress** (and optionally direct port `8420`, disabled by default), with interactive WebGL2 orbit/wireframe/parts/animation controls and on-demand path-traced rendering.
- **Built-in MCP Server (`bob-mcp`)** on port `8421` supporting both **Streamable HTTP** (`POST /mcp`, stateless and stateful `Mcp-Session-Id`) and **legacy HTTP+SSE** (`GET /sse` + `POST /messages`, compatible with Home Assistant's MCP Client integration), with **mandatory authentication** (`mcp_api_key`, auto-generated at `/config/mcp_api_key.txt` if omitted).
- **Multi-architecture support:** runs natively on `amd64` CPUs with AVX2/FMA/BMI2 (`x86-64-v3`), and automatically falls back to `qemu-x86_64 -cpu max` on `aarch64` and non-AVX2 `amd64` hosts/VMs.
- **Persistent workspace** in `/config/workspace` (`addon_config`), with automatic seeding of a starter `scene.pipe`, upstream `examples/` (`/config/examples`), and agent skill documentation (`/config/skills/bob`).
- **Optional SSL/TLS termination** using certificates from `/ssl` on direct ports `8420` and `8421`.
- **Security-hardened:** non-root `bob` user, mandatory API key, CSRF/Origin checks, symlink-safe initialization, root-owned `/run/bob-env` (`0600`), stripped `SUPERVISOR_TOKEN` / `BOB_MCP_API_KEY` from child processes, and Supervisor-only Ingress access. See [SECURITY.md](SECURITY.md).

## Quick Start

1. Add `https://github.com/Edevige/hassio-addons2` to your Home Assistant Add-on Store repositories.
2. Install **Bob** and click **Start**.
3. Open **Bob 3D** from the Home Assistant sidebar (Ingress). Direct port `8420` is disabled by default; see [DOCS.md](DOCS.md) to enable it.
4. Retrieve your API key from `mcp_api_key` (or `/config/mcp_api_key.txt` if auto-generated) and connect your AI agent or Home Assistant's MCP Client integration:
   - **Streamable HTTP:** `http://<home-assistant-ip>:8421/mcp` (`Authorization: Bearer <key>`)
   - **Legacy HTTP+SSE (Home Assistant MCP Client):** `http://<home-assistant-ip>:8421/sse?api_key=<key>`
5. See [DOCS.md](DOCS.md) for the full configuration reference, [SECURITY.md](SECURITY.md) for security details, and [tests/README.md](tests/README.md) for automated testing.
