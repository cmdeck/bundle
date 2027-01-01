#!/usr/bin/env bash
set -euo pipefail

# Shared parameterized build driver for cmdeck desktop applications
# (cmdeck_inspector, cmdeck_commander, cmdeck_shell_host).

if [[ -z "${CMDECK_TAG:-}" ]]; then
    echo "[cmdeck-build] ERROR: _cmdeck_build.sh must be invoked via build_inspector.sh, build_commander.sh, or build_shell.sh" >&2
    exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUNDLE_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
BUILD_DIR="${CMDECK_BUILD_DIR:-${BUNDLE_DIR}/build}"

CONFIG="Release"
CLEAN_BUILD=0
FORCE_CONFIGURE=0
RUN_TESTS=0
JOBS=""

show_help() {
    cat <<EOF
Usage: ${CMDECK_SCRIPT} [Release|Debug|RelWithDebInfo|MinSizeRel] [options]

Options:
  Release|Debug|RelWithDebInfo|MinSizeRel  Build configuration (default: Release)
  -c, --clean                              Delete build directory before configuring
  -r, --reconfigure                        Force CMake re-configuration
  -t, --test                               Build and run unit & header purity tests (KEEL_MEM_DIAG=full)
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
            [[ $# -ge 2 ]] || { echo "[${CMDECK_TAG}] ERROR: --build-dir requires a path" >&2; exit 2; }
            BUILD_DIR="$2"
            shift 2
            ;;
        -j|--jobs)
            [[ $# -ge 2 ]] || { echo "[${CMDECK_TAG}] ERROR: --jobs requires a number" >&2; exit 2; }
            JOBS="$2"
            shift 2
            ;;
        -h|--help)
            show_help
            exit 0
            ;;
        *)
            echo "[${CMDECK_TAG}] ERROR: Unknown argument \"$1\" (use --help for usage)" >&2
            exit 2
            ;;
    esac
done

echo "============================================================"
echo " ${CMDECK_TITLE} Build (${CONFIG})"
echo " Bundle : ${BUNDLE_DIR}"
echo " Build  : ${BUILD_DIR}"
echo "============================================================"

if [[ "$CLEAN_BUILD" -eq 1 && -d "$BUILD_DIR" ]]; then
    echo "[${CMDECK_TAG}] Removing build directory: ${BUILD_DIR}"
    rm -rf "$BUILD_DIR"
fi

NEEDS_CONFIGURE="$FORCE_CONFIGURE"
if [[ ! -f "${BUILD_DIR}/CMakeCache.txt" ]]; then
    NEEDS_CONFIGURE=1
elif [[ "$NEEDS_CONFIGURE" -eq 0 ]]; then
    if ! grep -qE '^CMAKE_CONFIGURATION_TYPES:' "${BUILD_DIR}/CMakeCache.txt"; then
        CACHED_TYPE="$(grep -E '^CMAKE_BUILD_TYPE:STRING=' "${BUILD_DIR}/CMakeCache.txt" | cut -d= -f2- || true)"
        if [[ -n "$CACHED_TYPE" && "$CACHED_TYPE" != "$CONFIG" ]]; then
            NEEDS_CONFIGURE=1
        fi
    fi
    if [[ "${CMDECK_NEED_STANDALONE:-0}" -eq 1 ]] && grep -qE '^CMDECK_BUNDLE_BUILD_STANDALONE_APPS:BOOL=OFF$' "${BUILD_DIR}/CMakeCache.txt"; then
        NEEDS_CONFIGURE=1
    fi
    if [[ "$RUN_TESTS" -eq 1 ]] && grep -qE '^CMDECK_BUNDLE_BUILD_TESTS:BOOL=OFF$' "${BUILD_DIR}/CMakeCache.txt"; then
        NEEDS_CONFIGURE=1
    fi
fi

CMAKE_EXTRA_ARGS=()
if [[ "${CMDECK_NEED_STANDALONE:-0}" -eq 1 ]]; then
    CMAKE_EXTRA_ARGS+=(-DCMDECK_BUNDLE_BUILD_STANDALONE_APPS=ON)
fi
if [[ "$RUN_TESTS" -eq 1 ]]; then
    CMAKE_EXTRA_ARGS+=(-DCMDECK_BUNDLE_BUILD_TESTS=ON)
fi

if [[ "$NEEDS_CONFIGURE" -eq 1 ]]; then
    echo "[${CMDECK_TAG}] Configuring CMake (${CONFIG})..."
    cmake -S "$BUNDLE_DIR" -B "$BUILD_DIR" -DCMAKE_BUILD_TYPE="$CONFIG" "${CMAKE_EXTRA_ARGS[@]}"
fi

TARGETS=("$CMDECK_TARGET")
if [[ "$RUN_TESTS" -eq 1 && -n "${CMDECK_TEST_TARGET:-}" ]]; then
    TARGETS+=("$CMDECK_TEST_TARGET")
fi

BUILD_CMD=(cmake --build "$BUILD_DIR" --config "$CONFIG" --target "${TARGETS[@]}")
if [[ -n "$JOBS" ]]; then
    BUILD_CMD+=(--parallel "$JOBS")
else
    BUILD_CMD+=(--parallel)
fi

echo "[${CMDECK_TAG}] Building ${TARGETS[*]} (${CONFIG})..."
"${BUILD_CMD[@]}"

if [[ "$RUN_TESTS" -eq 1 ]]; then
    echo "[${CMDECK_TAG}] Running CTest suite (${CONFIG}, KEEL_MEM_DIAG=full)..."
    KEEL_MEM_DIAG=full ctest --test-dir "${BUILD_DIR}/${CMDECK_SUBDIR}" -C "$CONFIG" --output-on-failure
fi

BIN_PATH="${BUILD_DIR}/${CMDECK_SUBDIR}/${CMDECK_TARGET}"
if [[ ! -f "$BIN_PATH" && -f "${BUILD_DIR}/${CMDECK_SUBDIR}/${CONFIG}/${CMDECK_TARGET}" ]]; then
    BIN_PATH="${BUILD_DIR}/${CMDECK_SUBDIR}/${CONFIG}/${CMDECK_TARGET}"
fi

echo ""
echo "============================================================"
echo " ${CMDECK_TITLE} build succeeded (${CONFIG})!"
echo " Binary : ${BIN_PATH}"
echo "============================================================"
