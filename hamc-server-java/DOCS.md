# HAMC Server Java Documentation

HAMC Server Java runs [`itzg/docker-minecraft-server`](https://docker-minecraft-server.readthedocs.io/en/latest/) as a Home Assistant add-on using [`alexbelgium/hassio-addons`](https://github.com/alexbelgium/hassio-addons/tree/master/.templates) startup scripts and templates.

## Prerequisites & EULA

Before starting the server for the first time, review the [Minecraft End User License Agreement](https://www.minecraft.net/eula) and set `EULA: true` in the add-on's **Configuration** tab.

If `EULA` is `false` and `/data/eula.txt` does not already contain `eula=true`, the add-on logs a notice and exits cleanly without restarting in a loop.

## Ports & Networking

| Port | Default | Description |
| --- | --- | --- |
| `25565/tcp` | `25565` | Primary Minecraft Java Edition server port. Forward this TCP port on your router for external access. |
| `25565/udp` | Disabled (`null`) | GameSpy4 UDP query port. Map this port only if `ENABLE_QUERY` is `true`. |
| `25575/tcp` | Disabled (`null`) | RCON remote console port. **Keep disabled** unless you need external RCON access, and always set a strong `RCON_PASSWORD` first. |
| `19132/udp` | Disabled (`null`) | Optional UDP port for cross-play plugins (e.g., GeyserMC) or `TYPE: PUMPKIN`. |

> **Security Warning:** Never expose port `25575/tcp` (RCON) directly to the internet without a strong `RCON_PASSWORD` and firewall/VPN restrictions. Local console access via `docker exec` works without mapping `25575/tcp`.

## Data Persistence & File Access

| Container Path | Home Assistant Map | Purpose |
| --- | --- | --- |
| `/data` | `addon_config` (`rw`) | Persistent Minecraft server root (world saves, `server.properties`, jars, `mods/`, `plugins/`, `config/`, `logs/`, `whitelist.json`, `ops.json`, `server-icon.png`). |
| `/share` | `share` (`rw`) | Shared folder useful for importing local modpacks (`.mrpack`, custom server jars, icons) or backups. |
| `/hassio_data` | `data` (`rw`) | Internal Supervisor add-on data directory; `options.json` is symlinked to `/data/options.json` with mode `0600`. |

> **Note:** On Home Assistant OS, `addon_config` for this add-on is typically accessible at `/addon_configs/<repo_hash>_hamc/` via Samba, SSH, or Studio Code Server.

## Configuration Reference

All options can be configured in the Home Assistant UI (**Add-on → Configuration**) and map directly to `itzg/docker-minecraft-server` environment variables. Optional settings left empty are omitted so upstream defaults apply.

### Core & Server Identity

| Option | Default | Description |
| --- | --- | --- |
| `EULA` | `false` | Accept the Minecraft EULA (`true` required to start). |
| `TYPE` | `VANILLA` | Server type or modpack platform (`VANILLA`, `PAPER`, `PURPUR`, `FOLIA`, `PUFFERFISH`, `LEAF`, `FABRIC`, `QUILT`, `FORGE`, `NEOFORGE`, `CLEANROOM`, `BUKKIT`, `SPIGOT`, `SPONGEVANILLA`, `ARCLIGHT`, `MAGMA`, `MAGMA_MAINTAINED`, `KETTING`, `MOHIST`, `YOUER`, `BANNER`, `CUSTOM`, `AUTO_CURSEFORGE`, `MODRINTH`, `FTBA`, `GTNH`, `LIMBO`, `NANOLIMBO`, `CANYON`, `CRUCIBLE`, `POSEIDON`, `PUMPKIN`). |
| `VERSION` | `LATEST` | Minecraft version (`LATEST`, `SNAPSHOT`, or explicit version like `1.21.4`). |
| `SERVER_NAME` | `Minecraft Server` | Maps to `server-name` in `server.properties`. |
| `MOTD` | `A Minecraft Server powered by Home Assistant` | Server list message. Supports `§` formatting codes, `\n`, and `%VAR%` placeholders (e.g., `%TYPE%`, `%VERSION%`). |
| `ICON` | *(unset)* | URL or container path to an image automatically scaled to `64x64` `server-icon.png`. |
| `OVERRIDE_ICON` | *(unset)* | Replace an existing `server-icon.png` when `ICON` is set. |

### World & Gameplay (`server.properties`)

| Option | Default | Description |
| --- | --- | --- |
| `LEVEL` | `world` | World folder name (`level-name`). |
| `LEVEL_TYPE` | *(unset)* | World generator type (e.g., `minecraft:normal`, `minecraft:flat`, `minecraft:large_biomes`). |
| `SEED` | *(unset)* | World generation seed (`level-seed`). Quote negative seeds. |
| `MODE` | `survival` | Default game mode (`survival`, `creative`, `adventure`, `spectator`). |
| `FORCE_GAMEMODE` | `false` | Force default game mode on every login. |
| `DIFFICULTY` | `normal` | Difficulty (`peaceful`, `easy`, `normal`, `hard`). |
| `HARDCORE` | `false` | Enable hardcore mode. |
| `PVP` | `true` | Enable player-vs-player combat. |
| `MAX_PLAYERS` | `20` | Maximum concurrent players (`>= 1`). |
| `VIEW_DISTANCE` | `10` | View distance in chunks (`2`–`32`). |
| `SIMULATION_DISTANCE` | *(unset)* | Simulation distance in chunks (`3`–`32`). |
| `SPAWN_PROTECTION` | `0` | Spawn protection radius in blocks (`0` disables). |
| `MAX_WORLD_SIZE` | *(unset)* | Maximum world border radius (`1`–`29999984`). |
| `MAX_BUILD_HEIGHT` | *(unset)* | Max build height for older MC versions (`64`–`320`). |
| `MAX_TICK_TIME` | *(unset)* | Server watchdog timeout in ms (`-1` disables for heavy modpacks). |
| `PLAYER_IDLE_TIMEOUT` | *(unset)* | Idle kick timeout in minutes (`0` disables). |
| `ALLOW_NETHER` | `true` | Enable the Nether dimension. |
| `ALLOW_FLIGHT` | `false` | Allow flight in survival mode without kicking. |
| `GENERATE_STRUCTURES` | *(unset)* | Generate structures (villages, temples, etc.). |
| `SPAWN_ANIMALS` | *(unset)* | Spawn passive animals. |
| `SPAWN_MONSTERS` | *(unset)* | Spawn hostile monsters. |
| `SPAWN_NPCS` | *(unset)* | Spawn villagers. |
| `ONLINE_MODE` | `true` | Verify players with Mojang/Microsoft auth servers. |
| `ENFORCE_SECURE_PROFILE` | *(unset)* | Require Mojang-signed chat keys. |
| `ENABLE_COMMAND_BLOCK` | `false` | Enable command blocks. |
| `ANNOUNCE_PLAYER_ACHIEVEMENTS` | *(unset)* | Legacy setting for Minecraft versions prior to 1.12. |
| `OVERRIDE_SERVER_PROPERTIES` | `true` | Update `server.properties` from add-on options on each start. Set `false` to edit `/data/server.properties` manually. |

### Players, Whitelist & Operators

| Option | Default | Description |
| --- | --- | --- |
| `ENABLE_WHITELIST` | `false` | Enable `white-list` in `server.properties`. |
| `ENFORCE_WHITELIST` | *(unset)* | Kick removed players immediately on whitelist reload. |
| `WHITELIST` | *(unset)* | Comma-separated Java usernames or UUIDs. |
| `EXISTING_WHITELIST_FILE` | *(unset)* | Strategy for existing `whitelist.json`: `SKIP`, `SYNCHRONIZE`, `MERGE`, `SYNC_FILE_MERGE_LIST`. |
| `OPS` | *(unset)* | Comma-separated Java usernames or UUIDs to grant operator access. |
| `EXISTING_OPS_FILE` | *(unset)* | Strategy for existing `ops.json`: `SKIP`, `SYNCHRONIZE`, `MERGE`, `SYNC_FILE_MERGE_LIST`. |
| `OP_PERMISSION_LEVEL` | *(unset)* | Default operator permission level (`1`–`4`). |

### Resource Pack

| Option | Default | Description |
| --- | --- | --- |
| `RESOURCE_PACK` | *(unset)* | HTTP/HTTPS URL to a custom resource pack ZIP. |
| `RESOURCE_PACK_SHA1` | *(unset)* | Optional SHA-1 checksum of the pack. |
| `RESOURCE_PACK_ENFORCE` | *(unset)* | Kick clients that decline the resource pack. |

### JVM, Memory & Performance

| Option | Default | Description |
| --- | --- | --- |
| `MEMORY` | `2G` | Sets both `-Xms` and `-Xmx` (e.g., `2G`, `4096M`, or `75%`). Leave ~25% container/host RAM headroom for non-heap memory. |
| `INIT_MEMORY` | *(unset)* | Optional independent `-Xms` value (defaults to `MEMORY` when empty/unset). |
| `MAX_MEMORY` | *(unset)* | Optional independent `-Xmx` value (defaults to `MEMORY` when empty/unset). |
| `USE_AIKAR_FLAGS` | `false` | Enable Aikar's tuned G1GC flags. |
| `USE_MEOWICE_FLAGS` | `false` | Enable MeowIce's updated flags for Java 17+. |
| `USE_SIMD_FLAGS` | *(unset)* | Enable SIMD JVM flags where supported. |
| `JVM_OPTS` | *(unset)* | Extra space-delimited JVM options. |
| `JVM_XX_OPTS` | *(unset)* | Extra space-delimited `-XX` JVM options. |
| `JVM_DD_OPTS` | *(unset)* | Comma-separated `name=value` (or `name:value`) `-D` system properties. |
| `EXTRA_ARGS` | *(unset)* | Extra arguments passed after the server jar filename. |

### Modpacks, Mods & Plugins

| Option | Default | Description |
| --- | --- | --- |
| `CF_API_KEY` | *(unset)* | Optional CurseForge API key (Java 17+ images include a built-in key). |
| `CF_PAGE_URL` | *(unset)* | CurseForge modpack or file URL (`TYPE: AUTO_CURSEFORGE`). |
| `CF_SLUG` | *(unset)* | CurseForge modpack slug (e.g., `all-the-mods-10`). |
| `CF_FILE_ID` | *(unset)* | Specific numeric CurseForge file ID. |
| `CF_FILENAME_MATCHER` | *(unset)* | Substring or `/regex/` matcher for CurseForge files. |
| `CF_EXCLUDE_MODS` | *(unset)* | Comma/space-separated CurseForge slugs/IDs to exclude. |
| `CF_FORCE_INCLUDE_MODS` | *(unset)* | Comma/space-separated CurseForge slugs/IDs to include. |
| `MODRINTH_MODPACK` | *(unset)* | Modrinth slug, ID, URL, `.mrpack` URL, or container path (`TYPE: MODRINTH`). |
| `MODRINTH_LOADER` | *(unset)* | Filter by mod loader (`forge`, `fabric`, `quilt`, `neoforge`). |
| `MODRINTH_VERSION` | *(unset)* | Pin a specific Modrinth version ID or number. |
| `MODRINTH_PROJECTS` | *(unset)* | Auto-download Modrinth mods/plugins/datapacks. |
| `MODRINTH_DOWNLOAD_DEPENDENCIES` | *(unset)* | Dependency mode (`none`, `required`, `optional`). |
| `FTB_MODPACK_ID` | *(unset)* | FTB modpack ID (`TYPE: FTBA`). |
| `FTB_MODPACK_VERSION_ID` | *(unset)* | FTB modpack version ID. |
| `SPIGET_RESOURCES` | *(unset)* | Comma-separated SpigotMC resource IDs for Spigot/Paper. |
| `CUSTOM_SERVER` | *(unset)* | URL or container path to custom JAR (`TYPE: CUSTOM`). |

### RCON, Query, Auto-Pause, Auto-Stop & Lifecycle

| Option | Default | Description |
| --- | --- | --- |
| `ENABLE_RCON` | `true` | Enable RCON (needed for graceful shutdown and `rcon-cli`). |
| `RCON_PASSWORD` | *(unset)* | Strong password for RCON. Randomly generated on each start if empty. |
| `BROADCAST_RCON_TO_OPS` | *(unset)* | Broadcast RCON commands to online operators. |
| `ENABLE_QUERY` | *(unset)* | Enable UDP Query protocol (also map `25565/udp`). |
| `ENABLE_AUTOPAUSE` | *(unset)* | Pause Java process when idle. Incompatible with `ENABLE_AUTOSTOP`. |
| `AUTOPAUSE_TIMEOUT_EST` | *(unset)* | Seconds after last player leaves before pausing (upstream default `3600`). |
| `AUTOPAUSE_TIMEOUT_INIT` | *(unset)* | Seconds after startup with no players before pausing (upstream default `600`). |
| `AUTOPAUSE_KNOCK_INTERFACE` | *(unset)* | Network interface for `knockd` (upstream default `eth0`). |
| `ENABLE_AUTOSTOP` | *(unset)* | Stop server when idle. Incompatible with `ENABLE_AUTOPAUSE` (auto-disabled if both are true). |
| `AUTOSTOP_TIMEOUT_EST` | *(unset)* | Seconds after last player leaves before stopping (upstream default `3600`). |
| `AUTOSTOP_TIMEOUT_INIT` | *(unset)* | Seconds after startup with no players before stopping (upstream default `1800`). |
| `STOP_DURATION` | `60` | Graceful stop wait time in seconds (`5`–`600`). |
| `STOP_SERVER_ANNOUNCE_DELAY` | *(unset)* | Delay in seconds after shutdown announcement (`0`–`300`). |
| `DISABLE_HEALTHCHECK` | *(unset)* | Disable `mc-monitor` Docker healthcheck. |

### System & Custom Environment (`alexbelgium` template)

| Option | Default | Description |
| --- | --- | --- |
| `TZ` | *(unset)* | Container timezone (e.g., `Europe/Rome`, `UTC`). |
| `PUID` | *(1000)* | Non-root Linux UID (`1`–`65534`) to run Minecraft and own `/data` files. **Always use `PUID` instead of `UID`** (`UID` is readonly in bash). |
| `PGID` | *(1000)* | Non-root Linux GID (`1`–`65534`) to run Minecraft and own `/data` files. |
| `env_vars` | `[]` | List of `{name, value}` pairs passed through as environment variables (supports any additional `itzg` variable and `!secret`). Do not duplicate keys already defined as add-on options or set `UID`, `SKIP_SUDO`, `LD_PRELOAD`/`LD_LIBRARY_PATH`, or `BASH_ENV`. |

## Security Notes

See [SECURITY.md](SECURITY.md) for the full threat model, findings, mitigations, and residual risks. Summary:

- Minecraft is always run non-root (`PUID`/`PGID` restricted to `1`–`65534`, `SKIP_SUDO` blocked and forced `false`, safe default `UMASK=0027`).
- `SUPERVISOR_TOKEN`, `HASSIO_TOKEN`, `BASHIO_SUPERVISOR_TOKEN`, `LD_PRELOAD`, `LD_LIBRARY_PATH`, and shell injection variables are stripped before launching Minecraft.
- Secret-bearing blocks injected into `/etc/bash.bashrc` are stripped at startup, and `/.env`, `/etc/environment`, `/run/hamc-env/*`, `/run/s6/container_environment`, `/etc/cont-init.d`, `/etc/services.d`, `/root/.bashrc`, and `/hassio_data/options.json` are locked to `root:root` (`0600`/`0700`).
- `LEVEL` rejects absolute paths and `..` traversal, and healthcheck `SERVER_HOST`/`SERVER_PORT` values are validated against flag injection.

## Example Configurations

### 1. Vanilla Server

```yaml
EULA: true
TYPE: VANILLA
VERSION: LATEST
SERVER_NAME: "Home Minecraft"
MOTD: "A %TYPE% %VERSION% server on Home Assistant"
MODE: survival
DIFFICULTY: normal
MAX_PLAYERS: 10
MEMORY: "4G"
OPS: "YourUsername"
ENABLE_WHITELIST: true
WHITELIST: "YourUsername,FriendUsername"
```

### 2. Paper Server with Plugins & MeowIce Flags

```yaml
EULA: true
TYPE: PAPER
VERSION: "1.21.4"
MOTD: "Paper server with tuned GC"
MEMORY: "4G"
USE_MEOWICE_FLAGS: true
MODRINTH_PROJECTS: "luckperms,chunky"
MODRINTH_DOWNLOAD_DEPENDENCIES: required
SPIGET_RESOURCES: "28140"
```

### 3. Auto CurseForge Modpack

```yaml
EULA: true
TYPE: AUTO_CURSEFORGE
CF_SLUG: all-the-mods-10
MEMORY: "8G"
MAX_TICK_TIME: -1
USE_AIKAR_FLAGS: true
STOP_DURATION: 120
```

> Use `CF_PAGE_URL` if you want to pin a specific file URL, or combine `CF_SLUG` with `CF_FILE_ID`.

### 4. Modrinth Modpack

```yaml
EULA: true
TYPE: MODRINTH
MODRINTH_MODPACK: prominence-2-rpg
MODRINTH_LOADER: fabric
MEMORY: "6G"
USE_MEOWICE_FLAGS: true
```

### 5. Advanced Variables via `env_vars`

Any variable from the [itzg documentation](https://docker-minecraft-server.readthedocs.io/en/latest/variables/) that is not already listed in the add-on schema can be set via `env_vars`:

```yaml
env_vars:
  - name: RCON_CMDS_STARTUP
    value: "say Server is online!"
  - name: PLUGINS
    value: "https://example.com/my-plugin.jar"
  - name: CUSTOM_SERVER_PROPERTIES
    value: "enable-jmx-monitoring=true"
  - name: SETUP_ONLY
    value: "false"
```

## Sending Commands (RCON)

With `ENABLE_RCON: true` (default), run commands directly inside the container using `rcon-cli` without exposing port `25575`:

```sh
docker exec -it addon_<repo_hash>_hamc rcon-cli
```

Or run a single command:

```sh
docker exec addon_<repo_hash>_hamc rcon-cli "list"
docker exec addon_<repo_hash>_hamc rcon-cli "whitelist add PlayerName"
```

## Java Versions & Architecture Notes

- `amd64` and `aarch64` builds use `itzg/minecraft-server:stable` (**Java 25 LTS**, Ubuntu).
- `armv7` builds use `itzg/minecraft-server:java17` (the newest tag that supports 32-bit ARMv7).
- Older Forge modpacks (e.g., Minecraft `1.12.2` requiring Java 8, or some `1.18–1.20` packs requiring Java 17/21) may fail with `UnsupportedClassVersionError` or `ClassCastException` on Java 25. To run those packs, change `build.yaml` locally (or fork this repo) to pin `itzg/minecraft-server:java8`, `java17`, or `java21` as described in the [itzg Java versions docs](https://docker-minecraft-server.readthedocs.io/en/latest/versions/java/).

## Troubleshooting

- **Server exits immediately with EULA message:** Set `EULA: true` in add-on Configuration, click **Save**, and restart.
- **Out of Memory (`OOMKilled` / exit `137`):** Lower `MEMORY`, reduce `VIEW_DISTANCE`/`SIMULATION_DISTANCE`, or ensure the Home Assistant host has at least 25% more free RAM than `MEMORY`.
- **`UnsupportedClassVersionError` or Forge Java errors:** Your chosen Minecraft version or modpack requires a different Java version (`java8`, `java17`, or `java21`). See [Java Versions](#java-versions--architecture-notes).
- **Manual edits to `server.properties` are overwritten on restart:** Set `OVERRIDE_SERVER_PROPERTIES: false`.
- **Both `ENABLE_AUTOPAUSE` and `ENABLE_AUTOSTOP` enabled:** They are mutually exclusive. The add-on logs a warning and disables `ENABLE_AUTOSTOP` automatically.
- **`UID: readonly variable` when using `env_vars`:** Never pass `UID` in `env_vars`. Use the `PUID` and `PGID` options instead.
- **Changing `SERVER_PORT`:** If you override `SERVER_PORT` via `env_vars` (only relevant with host networking), the add-on's healthcheck automatically reads it from `/run/hamc-env/health.env`.

## References

- [itzg/docker-minecraft-server Documentation](https://docker-minecraft-server.readthedocs.io/en/latest/)
- [itzg Environment Variables Reference](https://docker-minecraft-server.readthedocs.io/en/latest/variables/)
- [alexbelgium/hassio-addons Templates](https://github.com/alexbelgium/hassio-addons/tree/master/.templates)
- [Minecraft EULA](https://www.minecraft.net/eula)
