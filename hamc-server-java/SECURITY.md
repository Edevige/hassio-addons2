# Security Policy & Threat Model

This document describes the threat model, security findings addressed during hardening, residual risks, and vulnerability reporting for the HAMC Server Java Home Assistant add-on.

## Threat Model

The add-on runs `itzg/docker-minecraft-server` as a supervised service under `ha_entrypoint.sh`, with `/data` (`addon_config`), `/share`, and `/hassio_data` mounted read-write. Because Minecraft servers download and execute third-party Java code (modpacks, mods, plugins, custom jars) and accept remote player connections, the primary threats are:

1. **Privilege escalation to `root`** via `PUID=0`, `PGID=0`, `SKIP_SUDO=true`, or loader/shell injection variables (`LD_PRELOAD`, `BASH_ENV`, etc.).
2. **Secret leakage** (`SUPERVISOR_TOKEN`, `HASSIO_TOKEN`, `RCON_PASSWORD`, `CF_API_KEY`) to the unprivileged `minecraft` user through generated environment files (`/.env`, `/etc/environment`, `/etc/bash.bashrc`, `/run/s6/container_environment`), root init/service scripts, or child JVM processes.
3. **Symlink and path-traversal attacks** when root initialization scripts inspect `/data/options.json`, `/data/eula.txt`, or the configured `LEVEL` world directory.
4. **Unauthenticated or weak remote console exposure** via RCON (`25575/tcp`) or disabled Mojang authentication (`ONLINE_MODE: false`).
5. **Healthcheck flag injection** via crafted `SERVER_HOST` / `SERVER_PORT` values.

## Findings & Mitigations

| # | Finding | Mitigation |
| --- | --- | --- |
| 1 | **Secrets leaked via `00-global_var.sh` into world-readable files** — `alexbelgium`'s `00-global_var.sh` injects all add-on options (including `RCON_PASSWORD` and `CF_API_KEY`) into `/etc/bash.bashrc`, `/run/s6/container_environment`, `/etc/cont-init.d/*.sh`, and `/etc/services.d/minecraft/run`. | `Dockerfile` sets `ENV HOME=/root` and locks `/etc/cont-init.d`, `/etc/services.d`, and `/run/s6` to `root:root` `0700`. `20-hamc_init.sh` re-enforces `root:root` `0600`/`0700` on `/.env`, `/etc/environment`, `/run/hamc-env`, `/run/s6/container_environment`, `/etc/cont-init.d`, `/etc/services.d`, and `/root/.bashrc`, and atomically strips the generated `# --- BEGIN ADDON ENV (generated) ---` block from `/etc/bash.bashrc` (keeping base `/etc/bash.bashrc` clean and `0644`). |
| 2 | **Minecraft could run as `root` via `PUID=0` or `SKIP_SUDO=true`** — `config.yaml` previously permitted `int(0,)` and `env_vars` could pass `SKIP_SUDO=true`. | `config.yaml` restricts `PUID` and `PGID` to `int(1,65534)?`. Both `20-hamc_init.sh` and `services.d/minecraft/run` reject out-of-range UID/GID values (falling back to `1000`) and force `SKIP_SUDO=false`. |
| 3 | **Supervisor tokens and loader/shell variables reaching the JVM** — third-party mods/plugins could read `SUPERVISOR_TOKEN` or hijack startup via `LD_PRELOAD`/`BASH_ENV`. | `services.d/minecraft/run` explicitly unsets `SUPERVISOR_TOKEN`, `HASSIO_TOKEN`, `BASHIO_SUPERVISOR_TOKEN`, `LD_PRELOAD`, `LD_LIBRARY_PATH`, `BASH_ENV`, `ENV`, `PROMPT_COMMAND`, `CDPATH`, and `GLOBIGNORE` before launching `/image/scripts/start`. `20-hamc_init.sh` also emits `unset` entries and warns when dangerous variables are present. |
| 4 | **Symlink / directory replacement hazards on `/data/options.json` and `/data/eula.txt`** — `/data` is writable by `minecraft`. | `00-a_link_options.sh` runs under `umask 077`, sets `/hassio_data/options.json` to `root:root` `0600`, and removes any non-symlink directory at `/data/options.json` before symlinking. `hamc_eula_file_accepted()` refuses symlinks and bounds reads to the first 50 lines. |
| 5 | **World directory path traversal (`LEVEL`)** — absolute paths or `..` segments could write world saves outside `/data`. | `20-hamc_init.sh` rejects `LEVEL` values starting with `/` or containing a `..` component by setting `HAMC_CONFIG_ERROR`, causing `services.d/minecraft/run` to exit cleanly (`0`) without starting the server. |
| 6 | **Healthcheck flag injection via `SERVER_HOST` / `SERVER_PORT`** — untrusted values written to `health.env` could inject flags into `mc-monitor`. | `20-hamc_init.sh` validates `SERVER_HOST` (`^[A-Za-z0-9._:-]+$`, not starting with `-`) and `SERVER_PORT` (`1`–`65535`), falling back safely to `localhost` and `25565`. |
| 7 | **Permissive default file creation mask** — `itzg` defaults to `UMASK=0002`, creating world-readable files (including `.rcon-cli.env`). | `20-hamc_init.sh` validates and defaults `UMASK` to `0027` and passes it explicitly from `services.d/minecraft/run`. |
| 8 | **Weak/exposed RCON and default-accepted EULA** — previous version exposed `25575/tcp` with `RCON_PASSWORD: "test"` and hardcoded `EULA: "TRUE"`. | `EULA` defaults to `false` (clean exit `0`, no crash loop). `25575/tcp`, `25565/udp`, and `19132/udp` default to `null`. Weak RCON passwords (`< 12` chars or common defaults) log warnings without printing the secret. |
| 9 | **Deprecated / dead code and build hygiene** — unused `S6_*` env vars, pre-`FROM` `ARG BUILD_VERSION`, deprecated `01-config_yaml.sh`, unused `01-custom_script.sh` and `yamllint`, runtime `ENV PACKAGES`, unquoted `BUILD_REF` label, deprecated `TYPE=CURSEFORGE`, and legacy default `ANNOUNCE_PLAYER_ACHIEVEMENTS`. | Removed dead S6 env vars, `01-config_yaml.sh`, `01-custom_script.sh`, `yamllint`, and `CURSEFORGE`; switched `PACKAGES` to `ARG`; quoted `"${BUILD_REF}"`; moved `ANNOUNCE_PLAYER_ACHIEVEMENTS` to optional `bool?`; pinned `bashio v0.19.0` with SHA-256 verification. |

## Residual Risks

- **Unpinned `alexbelgium` template scripts:** Following `alexbelgium/hassio-addons` conventions, `ha_automodules.sh`, `ha_autoapps.sh`, `ha_entrypoint.sh`, and `bashio-standalone.sh` are fetched from `master` at build time rather than pinned by commit SHA.
- **Third-party Minecraft mods and plugins:** Installing untrusted jars, modpacks, or `CUSTOM_SERVER` binaries runs arbitrary Java code inside the container as `PUID:PGID` with write access to `/data` and `/share`.
- **RCON password passed via `itzg` files:** When `ENABLE_RCON` is `true`, `itzg`'s upstream startup script writes `/data/.rcon-cli.env` and `/data/.rcon-cli.yaml` owned by the `minecraft` user (protected from world reads by `UMASK=0027`, but readable inside the `minecraft` process/account).
- **Cleartext Minecraft & RCON protocols:** Minecraft Java Edition and RCON do not encrypt traffic natively; never expose `25575/tcp` directly to the internet without a VPN or SSH tunnel.
- **Disabling `ONLINE_MODE`:** Setting `ONLINE_MODE: false` disables Mojang/Microsoft player authentication and allows username spoofing (including gaining `OPS` privileges).

## Reporting a Vulnerability

Please report security issues privately or via GitHub Issues on [Edevige/hassio-addons2](https://github.com/Edevige/hassio-addons2/issues) (do not include live passwords, API keys, or sensitive Home Assistant logs).
