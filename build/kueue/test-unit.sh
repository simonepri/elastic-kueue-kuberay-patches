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

cd "$ROOT/third_party/kueue"

if [ "$shard_total" -eq 1 ]; then
  if [ "$dry_run" -eq 1 ]; then
    echo "shard: 1/1"
    while IFS= read -r pkg; do
      [ -n "$pkg" ] && echo "pkg $pkg"
    done < <(go list ./pkg/...)
    exit 0
  fi
  exec go test -race ./pkg/...
fi

other_pkgs=()
has_split_pkg=0
while IFS= read -r pkg; do
  [ -z "$pkg" ] && continue
  if [ "$pkg" = "$SPLIT_PKG" ]; then
    has_split_pkg=1
  else
    other_pkgs+=("$pkg")
  fi
done < <(go list ./pkg/...)

shard_pkgs=()
for ((i = 0; i < ${#other_pkgs[@]}; i++)); do
  if [ $((i % shard_total)) -eq $((shard_index - 1)) ]; then
    shard_pkgs+=("${other_pkgs[$i]}")
  fi
done

shard_split_tests=()
if [ "$has_split_pkg" -eq 1 ]; then
  list_args=(test)
  if [ "$dry_run" -eq 0 ]; then
    list_args+=(-race)
  fi
  list_args+=(-list . "$SPLIT_PKG")

  split_tests=()
  while IFS= read -r line; do
    if [[ "$line" =~ ^(Test|Fuzz|Example) ]]; then
      split_tests+=("$line")
    fi
  done < <(go "${list_args[@]}")

  for ((i = 0; i < ${#split_tests[@]}; i++)); do
    if [ $((i % shard_total)) -eq $((shard_index - 1)) ]; then
      shard_split_tests+=("${split_tests[$i]}")
    fi
  done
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
