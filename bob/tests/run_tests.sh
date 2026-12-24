#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ADDON_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
IMAGE="bob-ha-addon:test-$$"

cleanup() {
    local rc=$?
    docker ps -a --filter "ancestor=${IMAGE}" -q | xargs -r docker rm -f >/dev/null 2>&1 || true
    if [[ "${KEEP_IMAGE:-0}" != "1" ]]; then
        docker rmi -f "${IMAGE}" >/dev/null 2>&1 || true
    else
        echo "KEEP_IMAGE=1: retaining ${IMAGE}"
    fi
    exit "${rc}"
}
trap cleanup EXIT

echo "==> [1/6] Checking shell script syntax (bash -n)"
while IFS= read -r -d '' sh_file; do
    bash -n "${sh_file}"
    echo "    OK: ${sh_file#"${ADDON_DIR}/"}"
done < <(find "${ADDON_DIR}/rootfs/etc/cont-init.d" "${ADDON_DIR}/rootfs/etc/services.d" -type f \( -name "*.sh" -o -name "run" \) -print0 | sort -z)

echo "==> [2/6] Checking Python syntax (ast.parse, no __pycache__)"
python3 -c '
import ast, sys
for path in sys.argv[1:]:
    with open(path, "r", encoding="utf-8") as fh:
        ast.parse(fh.read(), filename=path)
    print(f"    OK: {path}")
' "${ADDON_DIR}/rootfs/usr/local/lib/bob/bob-mcp-http.py" "${SCRIPT_DIR}/test_addon.py"

echo "==> [3/6] Checking YAML files"
if command -v ruby >/dev/null 2>&1; then
    ruby -ryaml -e '
        ARGV.each do |f|
            YAML.load_file(f)
            puts "    OK: #{f}"
        end
    ' "${ADDON_DIR}/config.yaml" "${ADDON_DIR}/translations/en.yaml"
else
    echo "    SKIP: ruby not installed"
fi

echo "==> [4/6] Checking updater.json, config.yaml defaults, and Dockerfile base image"
jq . "${ADDON_DIR}/updater.json" >/dev/null
echo "    OK: updater.json"
grep -Eq '^[[:space:]]*8420/tcp:[[:space:]]*null[[:space:]]*$' "${ADDON_DIR}/config.yaml" || {
    echo "ERROR: bob/config.yaml must set '8420/tcp: null' by default" >&2
    exit 1
}
echo "    OK: 8420/tcp: null"
if [[ -e "${ADDON_DIR}/build.yaml" ]]; then
    echo "ERROR: deprecated bob/build.yaml must not exist (base image belongs in Dockerfile)" >&2
    exit 1
fi
echo "    OK: bob/build.yaml absent"
grep -Eq '^FROM docker\.io/library/debian:bookworm-slim$' "${ADDON_DIR}/Dockerfile" || {
    echo "ERROR: bob/Dockerfile must contain 'FROM docker.io/library/debian:bookworm-slim'" >&2
    exit 1
}
echo "    OK: Dockerfile FROM pinned to docker.io/library/debian:bookworm-slim"

echo "==> [5/6] Checking PNG icon/logo dimensions"
python3 -c '
import struct, sys
expected = {
    sys.argv[1]: (512, 512),
    sys.argv[2]: (192, 192),
}
for path, (ew, eh) in expected.items():
    with open(path, "rb") as fh:
        sig = fh.read(8)
        if sig != b"\x89PNG\r\n\x1a\n":
            raise SystemExit(f"ERROR: {path} is not a PNG file")
        ihdr_len, ihdr_type = struct.unpack(">I4s", fh.read(8))
        if ihdr_type != b"IHDR" or ihdr_len < 8:
            raise SystemExit(f"ERROR: {path} missing valid IHDR chunk")
        w, h = struct.unpack(">II", fh.read(8))
        if (w, h) != (ew, eh):
            raise SystemExit(f"ERROR: {path} dimensions {w}x{h}, expected {ew}x{eh}")
        print(f"    OK: {path} ({w}x{h})")
' "${ADDON_DIR}/logo.png" "${ADDON_DIR}/icon.png"

echo "==> [6/6] Building test Docker image ${IMAGE} and running E2E suite"
# Pass a Supervisor-style Alpine BUILD_FROM arg to confirm the Dockerfile ignores it
docker build --build-arg BUILD_FROM=ghcr.io/home-assistant/amd64-base:latest -t "${IMAGE}" "${ADDON_DIR}"

IMAGE="${IMAGE}" python3 "${SCRIPT_DIR}/test_addon.py" -v
