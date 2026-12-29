#!/usr/bin/env bash
set -euo pipefail

# Configure and build the local cmdeck desktop shell preview (cmdeck_shell_host)
# via cmdeck/bundle.
#
# Usage:
#   scripts/linux/build_shell.sh [Release|Debug|RelWithDebInfo|MinSizeRel] [options]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUNDLE_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
BUILD_DIR="${CMDECK_BUILD_DIR:-${BUNDLE_DIR}/build}"

CONFIG="Release"
CLEAN_BUILD=0
FORCE_CONFIGURE=0
RUN_TESTS=0
JOBS=""

show_help() {
    cat <<'EOF'
Usage: scripts/linux/build_shell.sh [Release|Debug|RelWithDebInfo|MinSizeRel] [options]

Options:
  Release|Debug|RelWithDebInfo|MinSizeRel  Build configuration (default: Release)
  -c, --clean                              Delete build directory before configuring
  -r, --reconfigure                        Force CMake re-configuration
  -t, --test                               Build and run shell host unit & header tests
  --build-dir DIR                          Override CMake build directory (default: <bundle>/build)
  -j, --jobs N                             Parallel build jobs
  -h, --help                               Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        Release|Debug|RelWithDebInfo|MinSizeRel)
            CONFIG="$1"
            shift
            ;;
        -c|--clean)
            CLEAN_BUILD=1
            shift
            ;;
        -r|--reconfigure)
            FORCE_CONFIGURE=1
            shift
            ;;
        -t|--test)
            RUN_TESTS=1
            shift
            ;;
        --build-dir)
            [[ $# -ge 2 ]] || { echo "[cmdeck-shell] ERROR: --build-dir requires a path" >&2; exit 2; }
            BUILD_DIR="$2"
            shift 2
            ;;
        -j|--jobs)
            [[ $# -ge 2 ]] || { echo "[cmdeck-shell] ERROR: --jobs requires a number" >&2; exit 2; }
            JOBS="$2"
            shift 2
            ;;
        -h|--help)
            show_help
            exit 0
            ;;
        *)
            echo "[cmdeck-shell] ERROR: Unknown argument \"$1\" (use --help for usage)" >&2
            exit 2
            ;;
    esac
done

echo "============================================================"
echo " cmdeck Shell Host Preview Build (${CONFIG})"
echo " Bundle : ${BUNDLE_DIR}"
echo " Build  : ${BUILD_DIR}"
echo "============================================================"

if [[ "$CLEAN_BUILD" -eq 1 && -d "$BUILD_DIR" ]]; then
    echo "[cmdeck-shell] Removing build directory: ${BUILD_DIR}"
    rm -rf "$BUILD_DIR"
fi

NEEDS_CONFIGURE="$FORCE_CONFIGURE"
if [[ ! -f "${BUILD_DIR}/CMakeCache.txt" ]]; then
    NEEDS_CONFIGURE=1
elif [[ "$NEEDS_CONFIGURE" -eq 0 ]]; then
    CACHED_TYPE="$(grep -E '^CMAKE_BUILD_TYPE:STRING=' "${BUILD_DIR}/CMakeCache.txt" | cut -d= -f2- || true)"
    if [[ -n "$CACHED_TYPE" && "$CACHED_TYPE" != "$CONFIG" ]]; then
        NEEDS_CONFIGURE=1
    fi
fi

if [[ "$NEEDS_CONFIGURE" -eq 1 ]]; then
    echo "[cmdeck-shell] Configuring CMake (${CONFIG})..."
    cmake -S "$BUNDLE_DIR" -B "$BUILD_DIR" -DCMAKE_BUILD_TYPE="$CONFIG"
fi

TARGETS=(cmdeck_shell_host)
if [[ "$RUN_TESTS" -eq 1 ]]; then
    TARGETS+=(test_shell_host)
fi

BUILD_CMD=(cmake --build "$BUILD_DIR" --config "$CONFIG" --target "${TARGETS[@]}")
if [[ -n "$JOBS" ]]; then
    BUILD_CMD+=(--parallel "$JOBS")
else
    BUILD_CMD+=(--parallel)
fi

echo "[cmdeck-shell] Building ${TARGETS[*]} (${CONFIG})..."
"${BUILD_CMD[@]}"

if [[ "$RUN_TESTS" -eq 1 ]]; then
    echo "[cmdeck-shell] Running shell host CTest suite (${CONFIG})..."
    ctest --test-dir "${BUILD_DIR}/shell" -C "$CONFIG" --output-on-failure
fi

BIN_PATH="${BUILD_DIR}/shell/cmdeck_shell_host"
if [[ ! -f "$BIN_PATH" && -f "${BUILD_DIR}/shell/${CONFIG}/cmdeck_shell_host" ]]; then
    BIN_PATH="${BUILD_DIR}/shell/${CONFIG}/cmdeck_shell_host"
fi

echo ""
echo "============================================================"
echo " cmdeck Shell Host build succeeded (${CONFIG})!"
echo " Binary : ${BIN_PATH}"
echo "============================================================"
