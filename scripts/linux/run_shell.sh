#!/usr/bin/env bash
set -euo pipefail

# Launch the local cmdeck desktop shell preview (cmdeck_shell_host),
# automatically building it first if missing (or when --build is passed).
#
# Usage:
#   scripts/linux/run_shell.sh [Release|Debug|RelWithDebInfo|MinSizeRel] [options] [app args...]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUNDLE_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
BUILD_DIR="${CMDECK_BUILD_DIR:-${BUNDLE_DIR}/build}"

CONFIG="Release"
FORCE_BUILD=0
RESET_ROOTFS=0
APP_ARGS=()

show_help() {
    cat <<'EOF'
Usage: scripts/linux/run_shell.sh [Release|Debug|RelWithDebInfo|MinSizeRel] [options] [app args...]

Options:
  Release|Debug|RelWithDebInfo|MinSizeRel  Build configuration (default: Release)
  -b, --build                              Rebuild cmdeck_shell_host before launching
  --reset-rootfs                           Delete default cmdeck_host_rootfs sandbox before launch
  --build-dir DIR                          Override CMake build directory (default: <bundle>/build)
  -h, --help                               Show this help message

Forwarded arguments to cmdeck_shell_host:
  --root DIR                               Use custom sandbox VFS root directory
  --dump-screenshots DIR                   Render all shell views to PNG files and exit
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        Release|Debug|RelWithDebInfo|MinSizeRel)
            CONFIG="$1"
            shift
            ;;
        -b|--build)
            FORCE_BUILD=1
            shift
            ;;
        --reset-rootfs)
            RESET_ROOTFS=1
            shift
            ;;
        --build-dir)
            [[ $# -ge 2 ]] || { echo "[cmdeck-shell] ERROR: --build-dir requires a path" >&2; exit 2; }
            BUILD_DIR="$2"
            shift 2
            ;;
        -h|--help)
            show_help
            exit 0
            ;;
        *)
            APP_ARGS+=("$1")
            shift
            ;;
    esac
done

resolve_bin() {
    BIN_PATH=""
    BIN_DIR=""
    for candidate in "${BUILD_DIR}/shell/${CONFIG}/cmdeck_shell_host" "${BUILD_DIR}/shell/cmdeck_shell_host"; do
        if [[ -x "$candidate" ]]; then
            BIN_PATH="$candidate"
            BIN_DIR="$(dirname "$candidate")"
            return
        fi
    done
}

resolve_bin
if [[ -z "$BIN_PATH" ]]; then
    FORCE_BUILD=1
fi

if [[ "$FORCE_BUILD" -eq 1 ]]; then
    "${SCRIPT_DIR}/build_shell.sh" "$CONFIG" --build-dir "$BUILD_DIR"
    resolve_bin
fi

if [[ -z "$BIN_PATH" ]]; then
    echo "[cmdeck-shell] ERROR: cmdeck_shell_host not found under ${BUILD_DIR}/shell" >&2
    exit 1
fi

if [[ "$RESET_ROOTFS" -eq 1 && -d "${BIN_DIR}/cmdeck_host_rootfs" ]]; then
    echo "[cmdeck-shell] Resetting sandbox rootfs: ${BIN_DIR}/cmdeck_host_rootfs"
    rm -rf "${BIN_DIR}/cmdeck_host_rootfs"
fi

echo "[cmdeck-shell] Launching: ${BIN_PATH} ${APP_ARGS[*]:-}"
exec "$BIN_PATH" "${APP_ARGS[@]}"
