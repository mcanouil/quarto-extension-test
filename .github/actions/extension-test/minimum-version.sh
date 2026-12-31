#!/usr/bin/env bash
# Print the minimum Quarto version of a repository, which is the highest
# `quarto-required` of the manifests under <root>/_extensions/*/.
# A version must have three parts, because a Quarto release has that name.
#
# Usage: minimum-version.sh <root>
set -euo pipefail

fail() {
  printf 'Error: %s\n' "$1" >&2
  exit 1
}

root="${1:-.}"
versions=()

for manifest in "${root}"/_extensions/*/_extension.yml; do
  [[ -f "${manifest}" ]] || fail "no _extension.yml under ${root}/_extensions."
  required="$(sed -n 's/^quarto-required:[[:space:]]*//p' "${manifest}" | tr -d "\"'\r" | sed 's/[[:space:]]*\(#.*\)\{0,1\}$//')"
  [[ -n "${required}" ]] || fail "${manifest} has no quarto-required."
  [[ "${required}" =~ ^\>=[[:space:]]*([0-9]+(\.[0-9]+)*)$ ]] ||
    fail "${manifest}: quarto-required must be >=<version>, not ${required}."
  version="${BASH_REMATCH[1]}"
  [[ "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    fail "${manifest}: quarto-required needs three parts, such as >=1.9.38, not ${required}."
  versions+=("${version}")
done

printf '%s\n' "${versions[@]}" | sort -V | tail -n 1
