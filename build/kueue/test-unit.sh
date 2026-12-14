#!/usr/bin/env bash
# Run patched Kueue unit tests, optionally sharded across parallel workers.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SPLIT_PKG="sigs.k8s.io/kueue/pkg/scheduler/preemption"

shard_spec=""
dry_run=0

while [ $# -gt 0 ]; do
  case "$1" in
    --shard)
      if [ $# -lt 2 ]; then
        echo "error: --shard requires a K/N value" >&2
        exit 2
      fi
      shard_spec="$2"
      shift 2
      ;;
    --shard=*)
      shard_spec="${1#--shard=}"
      shift
      ;;
    --dry-run)
      dry_run=1
      shift
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

shard_index=1
shard_total=1
if [ -n "$shard_spec" ]; then
  if [[ ! "$shard_spec" =~ ^([1-9][0-9]*)/([1-9][0-9]*)$ ]]; then
    echo "error: invalid --shard value '$shard_spec' (expected K/N with 1 <= K <= N)" >&2
    exit 2
  fi
  shard_index="${BASH_REMATCH[1]}"
  shard_total="${BASH_REMATCH[2]}"
  if [ "$shard_index" -gt "$shard_total" ]; then
    echo "error: shard index $shard_index exceeds total shards $shard_total" >&2
    exit 2
  fi
fi

select_shard_items() {
  local idx="$1" total="$2"
  shift 2
  local i=0 item
  for item in "$@"; do
    if [ $((i % total)) -eq $((idx - 1)) ]; then
      printf '%s\n' "$item"
    fi
    i=$((i + 1))
  done
}

verify_partition() {
  local label="$1" total="$2"
  shift 2
  local expected union s shard_out
  expected="$(printf '%s\n' "$@" | LC_ALL=C sort)"
  union=""
  for ((s = 1; s <= total; s++)); do
    shard_out="$(select_shard_items "$s" "$total" "$@")"
    if [ -n "$shard_out" ]; then
      if [ -n "$union" ]; then
        union="${union}"$'\n'"${shard_out}"
      else
        union="$shard_out"
      fi
    fi
  done
  union="$(printf '%s\n' "$union" | LC_ALL=C sort)"
  if [ "$union" != "$expected" ]; then
    echo "error: shard partition self-check failed for $label" >&2
    exit 1
  fi
}

cd "$ROOT/third_party/kueue"

if [ "$shard_total" -eq 1 ]; then
  if [ "$dry_run" -eq 1 ]; then
    pkg_list="$(go list ./pkg/...)"
    if [ -z "$pkg_list" ]; then
      echo "error: go list ./pkg/... returned no packages" >&2
      exit 1
    fi
    echo "shard: 1/1"
    while IFS= read -r pkg; do
      [ -n "$pkg" ] && echo "pkg $pkg"
    done <<< "$pkg_list"
    exit 0
  fi
  exec go test -race ./pkg/...
fi

pkg_list="$(go list ./pkg/...)"
all_pkgs=()
other_pkgs=()
has_split_pkg=0
while IFS= read -r pkg; do
  [ -z "$pkg" ] && continue
  all_pkgs+=("$pkg")
  if [ "$pkg" = "$SPLIT_PKG" ]; then
    has_split_pkg=1
  else
    other_pkgs+=("$pkg")
  fi
done <<< "$pkg_list"

if [ "${#all_pkgs[@]}" -eq 0 ]; then
  echo "error: go list ./pkg/... returned no packages" >&2
  exit 1
fi

if [ "${#other_pkgs[@]}" -gt 0 ]; then
  verify_partition "packages" "$shard_total" "${other_pkgs[@]}"
fi

expected_all="$(printf '%s\n' "${all_pkgs[@]}" | LC_ALL=C sort)"
reconstructed_pkgs=(${other_pkgs[@]+"${other_pkgs[@]}"})
if [ "$has_split_pkg" -eq 1 ]; then
  reconstructed_pkgs+=("$SPLIT_PKG")
fi
reconstructed_all="$(printf '%s\n' "${reconstructed_pkgs[@]}" | LC_ALL=C sort)"
if [ "$reconstructed_all" != "$expected_all" ]; then
  echo "error: shard package split does not cover go list ./pkg/..." >&2
  exit 1
fi

shard_pkgs=()
if [ "${#other_pkgs[@]}" -gt 0 ]; then
  selected_pkgs="$(select_shard_items "$shard_index" "$shard_total" "${other_pkgs[@]}")"
  while IFS= read -r pkg; do
    [ -n "$pkg" ] && shard_pkgs+=("$pkg")
  done <<< "$selected_pkgs"
fi

shard_split_tests=()
if [ "$has_split_pkg" -eq 1 ]; then
  list_args=(test)
  if [ "$dry_run" -eq 0 ]; then
    list_args+=(-race)
  fi
  list_args+=(-list . "$SPLIT_PKG")

  split_output="$(go "${list_args[@]}")"
  split_tests=()
  while IFS= read -r line; do
    if [[ "$line" =~ ^(Test|Fuzz|Example)[A-Za-z0-9_]*$ ]]; then
      split_tests+=("$line")
    fi
  done <<< "$split_output"

  if [ "${#split_tests[@]}" -eq 0 ]; then
    echo "error: go test -list returned no runnable tests for $SPLIT_PKG" >&2
    exit 1
  fi

  verify_partition "$SPLIT_PKG tests" "$shard_total" "${split_tests[@]}"

  selected_tests="$(select_shard_items "$shard_index" "$shard_total" "${split_tests[@]}")"
  while IFS= read -r t; do
    [ -n "$t" ] && shard_split_tests+=("$t")
  done <<< "$selected_tests"
fi

if [ "$dry_run" -eq 1 ]; then
  echo "shard: ${shard_index}/${shard_total}"
  for pkg in ${shard_pkgs[@]+"${shard_pkgs[@]}"}; do
    echo "pkg $pkg"
  done
  for t in ${shard_split_tests[@]+"${shard_split_tests[@]}"}; do
    echo "test $SPLIT_PKG $t"
  done
  exit 0
fi

echo "Running Kueue unit test shard ${shard_index}/${shard_total}: ${#shard_pkgs[@]} packages, ${#shard_split_tests[@]} tests in $SPLIT_PKG"

if [ "${#shard_pkgs[@]}" -gt 0 ]; then
  go test -race "${shard_pkgs[@]}"
fi

if [ "${#shard_split_tests[@]}" -gt 0 ]; then
  IFS='|'
  pattern="^(${shard_split_tests[*]})$"
  unset IFS
  go test -race -run "$pattern" "$SPLIT_PKG"
fi
