#!/usr/bin/env bash
# Run patched Kueue integration test suites against envtest, optionally sharded.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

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

# Format: target|nprocs|filters
SUITES=(
  './test/integration/singlecluster/controller/jobs/job|1|--focus="ignoring PodsReady state from previous admission"'
  './test/integration/singlecluster/scheduler/podsready|1|--focus="RequeueState reset on sustained PodsReady"'
  './test/integration/singlecluster/scheduler|1|--focus="Greedy flavor fill"'
  './test/integration/singlecluster/tas|1|--focus="Topology Aware Scheduling residual wait parking"'
  './test/integration/singlecluster/tas/...|4|'
  './test/integration/singlecluster/controller/jobs/rayjob/...|1|'
  './test/integration/singlecluster/controller/jobs/raycluster/...|1|'
  './test/integration/singlecluster/webhook/jobs/...|1|--focus="RayCluster Webhook"'
)

selected=()
for ((i = 0; i < ${#SUITES[@]}; i++)); do
  if [ $((i % shard_total)) -eq $((shard_index - 1)) ]; then
    selected+=("${SUITES[$i]}")
  fi
done

if [ "$dry_run" -eq 1 ]; then
  echo "shard: ${shard_index}/${shard_total}"
  for entry in ${selected[@]+"${selected[@]}"}; do
    IFS='|' read -r target nprocs filters <<< "$entry"
    echo "suite $target nprocs=$nprocs filters=$filters"
  done
  exit 0
fi

if [ "${#selected[@]}" -eq 0 ]; then
  echo "No Kueue integration suites assigned to shard ${shard_index}/${shard_total}."
  exit 0
fi

cd "$ROOT/third_party/kueue"

deps=(compile-crd-manifests envtest ginkgo dep-crds ginkgo-top)
for entry in "${selected[@]}"; do
  IFS='|' read -r target _ _ <<< "$entry"
  if [[ "$target" == */kueuectl* ]]; then
    deps+=(kueuectl)
    break
  fi
done

make "${deps[@]}"

for entry in "${selected[@]}"; do
  IFS='|' read -r target nprocs filters <<< "$entry"
  make_args=(
    test-integration-run
    "INTEGRATION_TARGET=$target"
    "INTEGRATION_NPROCS=$nprocs"
  )
  if [ -n "$filters" ]; then
    make_args+=("INTEGRATION_FILTERS=$filters")
  fi
  make "${make_args[@]}"
done
