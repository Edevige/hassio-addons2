# Home Assistant Add-on: HAMC Server Java

Host a configurable **Minecraft: Java Edition** server inside Home Assistant, powered by [`itzg/docker-minecraft-server`](https://github.com/itzg/docker-minecraft-server) and packaged with [`alexbelgium/hassio-addons`](https://github.com/alexbelgium/hassio-addons/tree/master/.templates) templates.

## Features

- **Generalized Home Assistant Configuration** — Manage core server settings, `server.properties`, whitelist/ops, resource packs, JVM tuning, modpacks/plugins, RCON, Auto-Pause/Auto-Stop, and custom `env_vars` directly from the Home Assistant UI (no hardcoded worlds or modpacks).
- **Multi-Platform & Modpack Support** — Supports `VANILLA`, `PAPER`, `PURPUR`, `FOLIA`, `FABRIC`, `QUILT`, `FORGE`, `NEOFORGE`, `SPIGOT`, `BUKKIT`, `SPONGEVANILLA`, `AUTO_CURSEFORGE`, `MODRINTH`, `FTBA`, `GTNH`, `CUSTOM`, hybrid servers, and more.
- **Modern Java & Multi-Arch Base** — Uses `itzg/minecraft-server:stable` (Java 25 LTS) on `amd64` and `aarch64`, and `itzg/minecraft-server:java17` on `armv7`.
- **Safe Defaults & Hardening**:
  - `EULA` defaults to `false` and exits cleanly (no crash loop) until accepted.
  - RCON port `25575/tcp` is disabled by default and no weak password is preconfigured.
  - `SUPERVISOR_TOKEN` and `HASSIO_TOKEN` are stripped before launching Minecraft.
  - Generated env files (`/.env`, `/etc/environment`, `/run/hamc-env/*`) and `/hassio_data/options.json` are restricted to `root:root` mode `0600`.
  - Runs Minecraft as non-root `PUID`/`PGID` (`1`–`65534`, default `1000:1000`) with `SKIP_SUDO` blocked and `UMASK=0027`.
  - See [SECURITY.md](SECURITY.md) for the full threat model and mitigations.
- **Persistent Storage** — World saves, server jars, mods, plugins, and configs persist in `/data` (mapped to `addon_config`), with `/share` also mounted read-write.
- **Full `itzg` Compatibility** — Pass any additional variable documented in the [docker-minecraft-server docs](https://docker-minecraft-server.readthedocs.io/en/latest/) via `env_vars`.

## Supported Ports

| Port | Default | Purpose |
| --- | --- | --- |
| `25565/tcp` | `25565` | Minecraft Java Edition Server |
| `25565/udp` | Disabled (`null`) | Query protocol (when `ENABLE_QUERY: true`) |
| `25575/tcp` | Disabled (`null`) | RCON Remote Console (set a strong `RCON_PASSWORD` first) |
| `19132/udp` | Disabled (`null`) | Optional Bedrock / GeyserMC / Pumpkin UDP |

## Quick Start

1. Add `https://github.com/Edevige/hassio-addons2` to your Home Assistant Add-on Store repositories.
2. Install **HAMC Server Java**.
3. Open the **Configuration** tab:
   - Review the [Minecraft EULA](https://www.minecraft.net/eula) and toggle **Accept Minecraft EULA (`EULA`)** to **on**.
   - Choose your **Server Type (`TYPE`)**, **Version (`VERSION`)**, and **Memory (`MEMORY`)**.
   - Optionally configure `MOTD`, `MODE`, `DIFFICULTY`, `OPS`, `WHITELIST`, or modpack settings.
4. Click **Save** and **Start** the add-on.
5. Connect from Minecraft: Java Edition using `<home-assistant-ip>:25565`. To play from outside your network, forward TCP port `25565` on your router.

## Documentation

- [DOCS.md](DOCS.md) — Full configuration reference, YAML examples (Vanilla, Paper, CurseForge, Modrinth), RCON commands, Java versions, and troubleshooting.
- [SECURITY.md](SECURITY.md) — Threat model, security hardening details, and residual risks.
- [CHANGELOG.md](CHANGELOG.md) — Release history and upgrade notes from `1.x` to `2.0.0`.

## Credits & References

- [`itzg/docker-minecraft-server`](https://github.com/itzg/docker-minecraft-server) ([Documentation](https://docker-minecraft-server.readthedocs.io/en/latest/))
- [`alexbelgium/hassio-addons`](https://github.com/alexbelgium/hassio-addons/tree/master/.templates) add-on templates
- Original HAMC add-on inspiration by [williamcorsel](https://github.com/williamcorsel)
