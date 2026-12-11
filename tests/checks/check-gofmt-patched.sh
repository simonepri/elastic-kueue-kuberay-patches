#!/usr/bin/env bash
# Fail if any Go file added or modified by the Kueue patch stack is not formatted with gofmt.

set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
target="$root/third_party/kueue"

if [ ! -d "$target/.git" ]; then
  echo "third_party/kueue is not initialized; run 'mise run patch:kueue' first" >&2
  exit 1
fi

files=()
while IFS= read -r -d '' path; do
  [ -f "$target/$path" ] && files+=("$target/$path")
done < <(
  {
    git -C "$target" diff -z --name-only --diff-filter=ACMR -- '*.go'
    git -C "$target" ls-files -z --others --exclude-standard -- '*.go'
  } | sort -zu
)

if [ "${#files[@]}" -eq 0 ]; then
  echo "no patched Go files found in third_party/kueue" >&2
  exit 1
fi

unformatted="$(gofmt -l "${files[@]}")"
if [ -n "$unformatted" ]; then
  echo "patched Kueue Go files need gofmt:" >&2
  printf '%s\n' "$unformatted" | sed "s|^$target/||" >&2
  exit 1
fi

echo "ok: ${#files[@]} patched Kueue Go files pass gofmt"
