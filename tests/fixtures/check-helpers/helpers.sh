#!/usr/bin/env bash
# Run one helper of the shared library. $1 is the helper, the rest its arguments.
set -euo pipefail

# shellcheck source=/dev/null # lib.sh is checked on its own
source "$(dirname "${BASH_SOURCE[0]}")/../../../_extensions/extension-test/checks/lib.sh"

# A hook finds the browser before it runs a probe.
if [ "$1" = probe_slides ]; then
	find_browser
fi
"$@"
