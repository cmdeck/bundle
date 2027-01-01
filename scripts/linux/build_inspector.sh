#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export CMDECK_TAG="cmdeck-inspector"
export CMDECK_TITLE="cmdeck Inspector"
export CMDECK_SCRIPT="scripts/linux/build_inspector.sh"
export CMDECK_SUBDIR="inspector"
export CMDECK_TARGET="cmdeck_inspector"
export CMDECK_TEST_TARGET="test_cmdeck_inspector"
export CMDECK_NEED_STANDALONE="1"

exec "${SCRIPT_DIR}/_cmdeck_build.sh" "$@"
