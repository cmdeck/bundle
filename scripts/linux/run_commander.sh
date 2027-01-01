#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export CMDECK_TAG="cmdeck-commander"
export CMDECK_SCRIPT="scripts/linux/run_commander.sh"
export CMDECK_BUILD_SCRIPT="build_commander.sh"
export CMDECK_SUBDIR="commander"
export CMDECK_TARGET="cmdeck_commander"
export CMDECK_ALLOW_RESET_ROOTFS="0"
export CMDECK_HELP_USAGE="[left_dir] [right_dir]"
export CMDECK_HELP_DETAILS="[left_dir] [right_dir]  Optional initial directories for Left and Right Commander panes"

exec "${SCRIPT_DIR}/_cmdeck_run.sh" "$@"
