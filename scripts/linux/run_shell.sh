#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export CMDECK_TAG="cmdeck-shell"
export CMDECK_SCRIPT="scripts/linux/run_shell.sh"
export CMDECK_BUILD_SCRIPT="build_shell.sh"
export CMDECK_SUBDIR="shell"
export CMDECK_TARGET="cmdeck_shell_host"
export CMDECK_ALLOW_RESET_ROOTFS="1"
export CMDECK_HELP_USAGE="[app args...]"
export CMDECK_HELP_DETAILS="--root DIR (custom sandbox VFS root) | --dump-screenshots DIR (render all shell views to PNG)"

exec "${SCRIPT_DIR}/_cmdeck_run.sh" "$@"
