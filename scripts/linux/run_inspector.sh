#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export CMDECK_TAG="cmdeck-inspector"
export CMDECK_SCRIPT="scripts/linux/run_inspector.sh"
export CMDECK_BUILD_SCRIPT="build_inspector.sh"
export CMDECK_SUBDIR="inspector"
export CMDECK_TARGET="cmdeck_inspector"
export CMDECK_ALLOW_RESET_ROOTFS="0"
export CMDECK_HELP_USAGE="[files...]"
export CMDECK_HELP_DETAILS="[file1] [file2 ...]  Files to open in Inspector tabs (.mat, .h5, .fig, .zip, .7z, .tar.*, .dcm, .wav, .json, .xml, .md, ...)"

exec "${SCRIPT_DIR}/_cmdeck_run.sh" "$@"
