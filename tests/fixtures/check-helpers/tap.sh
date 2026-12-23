#!/usr/bin/env bash
# One passing and one failing check through the shared library.
set -euo pipefail

# shellcheck source=/dev/null # lib.sh is checked on its own
source "$(dirname "${BASH_SOURCE[0]}")/../../../_extensions/extension-test/checks/lib.sh"

expect "passes" "a command that succeeds" true
expect "fails" "a command that fails" false
tap_done
