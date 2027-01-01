#!/usr/bin/env bash
# Print the path of the typst that q2 must use: QUARTO_TYPST when it is set,
# and the typst that Quarto ships when it is not.
# Without either, print no path, and a warning on standard error.
set -euo pipefail

if [[ -n "${QUARTO_TYPST:-}" ]]; then
  printf '%s\n' "${QUARTO_TYPST}"
  exit 0
fi

# The first line of `quarto --paths` is the bin folder.
paths="$(quarto --paths)"
bin="${paths%%$'\n'*}"
# The action installs q2 for Linux on x86_64 only.
typst="${bin}/tools/x86_64/typst"
if [[ ! -x "${typst}" ]]; then
  printf '::warning::Quarto has no typst at %s, so q2 looks for it on PATH. Without one, each Typst document fails on q2.\n' "${typst}" >&2
  exit 0
fi
printf '%s\n' "${typst}"
