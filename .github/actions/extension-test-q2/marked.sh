#!/usr/bin/env bash
# Run `q2 call test` once for each marked document, to find a stale mark.
# The file holds one line for each document: the path, a tab, and the reason.
# A failure is expected, so it prints nothing and never fails the step.
set -euo pipefail
shopt -s extglob

while IFS=$'\t' read -r document reason; do
  # q2 must not read the standard input of the loop, which is the list itself.
  output="$(q2 call test "${document}" 2>&1 </dev/null)" || continue
  # q2 exits 0 when it skips a document, so only a document that it ran counts.
  output="${output//$'\033'\[*([0-9;])m/}"
  [[ "${output}" =~ Results:\ [1-9][0-9]*\ passed ]] || continue
  printf '::notice::%s passes on q2 now. Remove its q2 mark: %s\n' "${document}" "${reason//%/%25}"
done <"${1:?usage: marked.sh <file>}"
