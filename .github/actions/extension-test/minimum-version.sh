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
highest=""

# Whether the first version is above the second, part by part, as numbers.
above() {
  local -a first second
  local index
  IFS=. read -ra first <<<"$1"
  IFS=. read -ra second <<<"$2"
  for index in 0 1 2; do
    if ((10#${first[index]} != 10#${second[index]})); then
      ((10#${first[index]} > 10#${second[index]}))
      return
    fi
  done
  return 1
}

for manifest in "${root}"/_extensions/*/_extension.yml; do
  [[ -f "${manifest}" ]] || fail "no _extension.yml under ${root}/_extensions."
  required="$(sed -n 's/^quarto-required:[[:space:]]*//p' "${manifest}" | tr -d "\"'\r" | sed 's/[[:space:]]*\(#.*\)\{0,1\}$//')"
  [[ -n "${required}" ]] || fail "${manifest} has no quarto-required."
  [[ "${required}" =~ ^\>=[[:space:]]*([0-9]+(\.[0-9]+)*)$ ]] ||
    fail "${manifest}: quarto-required must be >=<version>, not ${required}."
  version="${BASH_REMATCH[1]}"
  [[ "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    fail "${manifest}: quarto-required needs three parts, such as >=1.9.38, not ${required}."
  if [[ -z "${highest}" ]] || above "${version}" "${highest}"; then
    highest="${version}"
  fi
done

printf '%s\n' "${highest}"
