## 2.0.0

- **Generalized configuration:** Removed all hardcoded personal/modpack values (`EdevigeCraft 2`, `Bella raga`, `Edevige`, `all-the-mods-8`, `RCON_PASSWORD: "test"`, and the hardcoded `environment:` block) from `config.yaml`.
- **Expanded Home Assistant options:** Added typed options and validation for server identity, `server.properties`, whitelist/ops, resource packs, JVM memory & GC flags (Aikar, MeowIce, SIMD), modpack platforms (Auto CurseForge, Modrinth, FTB, Spiget, Custom), RCON, Query, Auto-Pause/Auto-Stop, lifecycle settings, `TZ`, `PUID`/`PGID` (`1`–`65534`), and `env_vars`.
- **Translations & documentation:** Added `translations/en.yaml` for every option and port, rewrote `README.md`, added `SECURITY.md`, and added comprehensive `DOCS.md` with configuration tables, YAML examples, RCON instructions, Java version notes, and troubleshooting.
- **Architecture & service refactor:** Replaced the blocking `cont-init.d/run.sh` with a supervised `services.d/minecraft/run` launcher, extracted shared helpers into `/usr/local/lib/hamc-common.sh`, and added `20-hamc_init.sh` to validate options, handle Auto-Pause/Auto-Stop mutual exclusion, sanitize blank optional variables (fixing the `INIT_MEMORY=""` trap), and generate `/run/hamc-env/runtime.env` and `health.env`.
- **Deprecation & hygiene cleanup:**
  - Removed deprecated `CURSEFORGE` from `TYPE` (use `AUTO_CURSEFORGE`), moved legacy `ANNOUNCE_PLAYER_ACHIEVEMENTS` (MC < 1.12) to optional `bool?`.
  - Removed deprecated `01-config_yaml.sh`, unused `01-custom_script.sh`, unused `yamllint`, dead `S6_*` env vars, and unused pre-`FROM` `ARG BUILD_VERSION`; switched `PACKAGES` to `ARG` and quoted `org.opencontainers.image.revision`.
- **Security hardening:**
  - `EULA` now defaults to `false` and exits cleanly (`0`) until accepted; `hamc_eula_file_accepted()` ignores symlinks and bounds reads.
  - Ports `25575/tcp` (RCON), `25565/udp` (Query), and `19132/udp` are disabled by default; weak RCON passwords (< 12 chars or common defaults) log warnings.
  - Set `ENV HOME=/root`, stripped secret-bearing generated env blocks from world-readable `/etc/bash.bashrc`, and locked down `/.env`, `/etc/environment`, `/run/hamc-env/*`, `/run/s6/container_environment`, `/etc/cont-init.d`, `/etc/services.d`, `/root/.bashrc`, and `/hassio_data/options.json` (`0600`/`0700`, `root:root`).
  - Enforced non-root execution (`PUID`/`PGID` `1`–`65534`, `SKIP_SUDO` blocked and forced `false`, safe default `UMASK=0027`).
  - Stripped `SUPERVISOR_TOKEN`, `HASSIO_TOKEN`, `BASHIO_SUPERVISOR_TOKEN`, `LD_PRELOAD`, `LD_LIBRARY_PATH`, and shell injection vars before launching Minecraft.
  - Added path-traversal protection for `LEVEL`, flag-injection validation for healthcheck `SERVER_HOST`/`SERVER_PORT`, and symlink/directory guards on `/data/options.json`.
  - Pinned `bashio v0.19.0` with SHA-256 verification and added HA-aware `HEALTHCHECK`.
- **Updated base images & build metadata:** Converted `build.yaml` from invalid JSON to clean YAML using `itzg/minecraft-server:stable` (Java 25 LTS) for `amd64`/`aarch64` and `itzg/minecraft-server:java17` for `armv7`, and added `updater.json`.

## 1.2.1.12
 - Prominence Tuned 

## 1.2.1.9
 - changed modpack to Homestead

## 1.2.1.4
 - changed to java 8-multiarch

## 1.2.1
 - test AUTO_CURSE_FORGE

## 1.2.0

- Exposed the RCON port (25575) for remote console access. Ensure to set a strong `RCON_PASSWORD` in the configuration to use this feature.
- Mount the data folder to `/addon_config` for easier access to configuration & world files by @meritw
- Fix the Gamemode option not working by renaming it to Mode

## 1.1.1

- Add ability to select server type by @joelhaasnoot

## 1.1.0

- Fixed HAOS option loading

## 1.0.0

- Initial release
