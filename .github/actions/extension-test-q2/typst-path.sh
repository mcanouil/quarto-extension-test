#!/usr/bin/env bash
# Print the path of the typst that q2 must use: QUARTO_TYPST when it is set,
# and the typst that Quarto ships when it is not.
set -euo pipefail

if [[ -n "${QUARTO_TYPST:-}" ]]; then
  printf '%s\n' "${QUARTO_TYPST}"
  exit 0
fi

# The first line is the folder of the programs, and the second the share folder.
paths="$(quarto --paths)"
bin="${paths%%$'\n'*}"
# The action installs q2 for Linux on x86_64 only.
typst="${bin}/tools/x86_64/typst"
if [[ ! -x "${typst}" ]]; then
  printf 'Error: Quarto has no typst at %s, and q2 needs it for Typst documents.\n' "${typst}" >&2
  exit 1
fi
printf '%s\n' "${typst}"
