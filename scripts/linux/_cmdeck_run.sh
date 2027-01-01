#!/usr/bin/env bash
set -euo pipefail

# Shared parameterized run driver for cmdeck desktop applications
# (cmdeck_inspector, cmdeck_commander, cmdeck_shell_host).

if [[ -z "${CMDECK_TAG:-}" ]]; then
    echo "[cmdeck-run] ERROR: _cmdeck_run.sh must be invoked via run_inspector.sh, run_commander.sh, or run_shell.sh" >&2
    exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUNDLE_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
BUILD_DIR="${CMDECK_BUILD_DIR:-${BUNDLE_DIR}/build}"

CONFIG="Release"
FORCE_BUILD=0
RESET_ROOTFS=0
DRY_RUN=0
APP_ARGS=()

show_help() {
    cat <<EOF
Usage: ${CMDECK_SCRIPT} [Release|Debug|RelWithDebInfo|MinSizeRel] [options] ${CMDECK_HELP_USAGE:-}

Options:
  Release|Debug|RelWithDebInfo|MinSizeRel  Build configuration (default: Release)
  -b, --build                              Rebuild ${CMDECK_TARGET} before launching
EOF
    if [[ "${CMDECK_ALLOW_RESET_ROOTFS:-0}" -eq 1 ]]; then
        echo "  --reset-rootfs                           Delete default cmdeck_host_rootfs sandbox before launch"
    fi
    cat <<EOF
  --build-dir DIR                          Override CMake build directory (default: <bundle>/build)
  --dry-run                                Resolve/build binary and print launch command without opening window
  -h, --help                               Show this help message
EOF
    if [[ -n "${CMDECK_HELP_DETAILS:-}" ]]; then
        printf "\nForwarded arguments to %s:\n  %s\n" "${CMDECK_TARGET}" "${CMDECK_HELP_DETAILS}"
    fi
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --)
            shift
            APP_ARGS+=("$@")
            break
            ;;
        Release|Debug|RelWithDebInfo|MinSizeRel)
            CONFIG="$1"
            shift
            ;;
        -b|--build)
            FORCE_BUILD=1
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --reset-rootfs)
            if [[ "${CMDECK_ALLOW_RESET_ROOTFS:-0}" -eq 1 ]]; then
                RESET_ROOTFS=1
                shift
            else
                APP_ARGS+=("$1")
                shift
            fi
            ;;
        --build-dir)
            [[ $# -ge 2 ]] || { echo "[${CMDECK_TAG}] ERROR: --build-dir requires a path" >&2; exit 2; }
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
    for candidate in \
        "${BUILD_DIR}/${CMDECK_SUBDIR}/${CONFIG}/${CMDECK_TARGET}" \
        "${BUILD_DIR}/${CMDECK_SUBDIR}/${CMDECK_TARGET}"; do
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
    "${SCRIPT_DIR}/${CMDECK_BUILD_SCRIPT}" "$CONFIG" --build-dir "$BUILD_DIR"
    resolve_bin
fi

if [[ -z "$BIN_PATH" ]]; then
    echo "[${CMDECK_TAG}] ERROR: ${CMDECK_TARGET} not found under ${BUILD_DIR}/${CMDECK_SUBDIR}" >&2
    exit 1
fi

if [[ "$RESET_ROOTFS" -eq 1 && -d "${BIN_DIR}/cmdeck_host_rootfs" ]]; then
    echo "[${CMDECK_TAG}] Resetting sandbox rootfs: ${BIN_DIR}/cmdeck_host_rootfs"
    rm -rf "${BIN_DIR}/cmdeck_host_rootfs"
fi

echo "[${CMDECK_TAG}] Launching: ${BIN_PATH}${APP_ARGS[*]:+ ${APP_ARGS[*]}}"
if [[ "$DRY_RUN" -eq 1 ]]; then
    exit 0
fi

exec "$BIN_PATH" "${APP_ARGS[@]}"
