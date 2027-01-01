#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export CMDECK_TAG="cmdeck-commander"
export CMDECK_TITLE="cmdeck Commander"
export CMDECK_SCRIPT="scripts/linux/build_commander.sh"
export CMDECK_SUBDIR="commander"
export CMDECK_TARGET="cmdeck_commander"
export CMDECK_TEST_TARGET="test_cmdeck_commander"
export CMDECK_NEED_STANDALONE="1"

exec "${SCRIPT_DIR}/_cmdeck_build.sh" "$@"
