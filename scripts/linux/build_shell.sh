#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export CMDECK_TAG="cmdeck-shell"
export CMDECK_TITLE="cmdeck Shell Host Preview"
export CMDECK_SCRIPT="scripts/linux/build_shell.sh"
export CMDECK_SUBDIR="shell"
export CMDECK_TARGET="cmdeck_shell_host"
export CMDECK_TEST_TARGET="test_shell_host"
export CMDECK_NEED_STANDALONE="0"

exec "${SCRIPT_DIR}/_cmdeck_build.sh" "$@"
