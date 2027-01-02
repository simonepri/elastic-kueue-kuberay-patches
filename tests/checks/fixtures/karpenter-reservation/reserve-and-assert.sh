#!/bin/bash
# Kind has no Karpenter: simulate launch/registration and kubelet Node status.
# The actual Kueue controllers and kube-scheduler perform admission and pod binding.
set -euo pipefail
. ./bounded-waits.sh
selector="kueue.x-k8s.io/workload-namespace=$NS"
test_nodes="example.com/reservation-test=$NS"
cleanup() {
  initial_status=$?
  rc=0
  if [ "$initial_status" != 0 ]; then
    kubectl -n "$NS" get workloads,pods -o yaml >&2 || true
    kubectl get nodes -l "$test_nodes" -o yaml >&2 || true
  fi
  kubectl -n "$NS" delete pod rogue --ignore-not-found --force --grace-period=0 --timeout=10s >/dev/null || rc=$?
  ./finish-job.sh reservation-gang || rc=$?
  kubectl delete nodeclaims -l "$test_nodes" --ignore-not-found --wait=false >/dev/null || rc=$?
  kubectl delete node -l "$test_nodes" --ignore-not-found --timeout=10s >/dev/null || rc=$?
  if [ "$initial_status" != 0 ]; then return "$initial_status"; fi
  return "$rc"
}
trap cleanup EXIT
# Keep the fake Nodes healthy while controllers reconcile.
heartbeat() {
  for node in $(kubectl get nodes -l "$test_nodes" -o name); do
    kubectl patch "$node" --subresource=status --type=merge -p "$(jq -nc --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{status:{conditions:[{type:"Ready",status:"True",reason:"KubeletReady",message:"simulated kubelet",lastHeartbeatTime:$now}]}}')" >/dev/null
  done
}
# wait_until SECONDS DESCRIPTION JQ_FILTER KUBECTL_ARGS...
wait_until() {
  local deadline description filter
  deadline=$(($(date +%s) + ${WAIT_TIMEOUT_SECONDS:-$1}))
  description=$2
  filter=$3
  shift 3
  while :; do
    heartbeat
    if kubectl "$@" -o json | jq -e "$filter" >/dev/null; then return 0; fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
      echo "Timed out waiting until $description" >&2
      return 1
    fi
    sleep 1
  done
}
wait_for_count 3 get nodeclaims -l "$selector"
claims=$(kubectl get nodeclaims -l "$selector" -o json)
# Half of 1 CPU minus Kind's 100m daemon request fits one 250m pod per claim.
echo "$claims" | jq -e '([.items[].metadata.annotations["kueue.x-k8s.io/karpenter-pods"]] | sort) == ["1","1","1"]'
echo "$claims" | jq -e '([.items[].spec.taints[] | select(.key == "karpenter.sh/claimed-by") | .value] | length) == 3'
names=$(echo "$claims" | jq -r '.items[].metadata.name')
wl=$(echo "$claims" | jq -r '.items[0].metadata.annotations["kueue.x-k8s.io/workload"] // .items[0].metadata.labels["kueue.x-k8s.io/workload"]')
kubectl -n "$NS" get workload "$wl" -o json | jq -e '
  any(.status.conditions[]; .type == "QuotaReserved" and .status == "True") and
  (any(.status.conditions[]; .type == "Admitted" and .status == "True") | not)'
for nc in $names; do
  kubectl label nodeclaim "$nc" "$test_nodes"
  kubectl patch nodeclaim "$nc" --subresource=status --type=merge -p '{"status":{"conditions":[{"type":"Launched","status":"True","reason":"Launched","message":"","lastTransitionTime":"2026-01-01T00:00:00Z"}]}}'
done
# Launched machines admit the gang before any Node exists.
wait_until 30 "the gang is admitted" 'any(.status.conditions[]; .type == "Admitted" and .status == "True")' -n "$NS" get workload "$wl"
# The starting taint keeps the gang away until the rogue pod, which tolerates only that taint, was refused.
for nc in $names; do
  node="reservation-$nc"
  kubectl get nodeclaim "$nc" -o json | jq --arg name "$node" --arg ns "$NS" '{
    apiVersion:"v1", kind:"Node", metadata:{name:$name, labels:(.metadata.labels + {
      "kubernetes.io/hostname":$name, "kubernetes.io/os":"linux", "example.com/reservation-test":$ns
    })}, spec:{taints:(.spec.taints + [{key:"example.com/starting", effect:"NoSchedule"}])}
  }' | kubectl create -f -
  # Room for one worker and Kind's DaemonSets, so each worker needs its own machine.
  kubectl patch node "$node" --subresource=status --type=merge -p '{"status":{"capacity":{"cpu":"1","memory":"1Gi","pods":"10"},"allocatable":{"cpu":"400m","memory":"1Gi","pods":"10"},"conditions":[{"type":"Ready","status":"True","reason":"KubeletReady","message":"simulated kubelet"}]}}'
  kubectl patch nodeclaim "$nc" --subresource=status --type=merge -p "$(jq -nc --arg node "$node" '{status:{nodeName:$node,conditions:[{type:"Launched",status:"True",reason:"Launched",message:"",lastTransitionTime:"2026-01-01T00:00:00Z"},{type:"Registered",status:"True",reason:"Registered",message:"",lastTransitionTime:"2026-01-01T00:00:00Z"}]}}')"
done
jq -nc --arg ns "$NS" '{apiVersion:"v1",kind:"Pod",metadata:{name:"rogue"},spec:{nodeSelector:{"example.com/reservation-test":$ns},tolerations:[{key:"example.com/starting",operator:"Exists"}],containers:[{name:"rogue",image:"busybox:latest",command:["sleep","300"]}]}}' | kubectl -n "$NS" create -f -
# The scheduler does not name the taint, so first check that claimed-by is the only one the rogue pod does not tolerate.
wait_until 30 "claimed-by is the only other taint of the machines" '
  (.items | length) == 3 and all(.items[]; ([.spec.taints[].key] | sort) == ["example.com/starting", "karpenter.sh/claimed-by"])' get nodes -l "$test_nodes"
wait_until 30 "the claimed-by taint refuses the rogue pod" '
  (.spec.nodeName // "") == "" and
  any(.status.conditions[]?; .type == "PodScheduled" and .status == "False" and (.message | contains("3 node(s) had untolerated taint")))' -n "$NS" get pod rogue
kubectl -n "$NS" delete pod rogue --force --grace-period=0 --timeout=10s >/dev/null
for nc in $names; do
  kubectl taint node "reservation-$nc" example.com/starting:NoSchedule-
done
wait_until 50 "the gang is bound to its machines" '
  (.items | length) == 3 and all(.items[]; (.spec.nodeName // "" | startswith("reservation-")) and (.spec.schedulingGates // [] | length) == 0) and
  ([.items[].spec.nodeName] | unique | length) == 3' -n "$NS" get pods -l job-name=reservation-gang
# A machine that runs its pods belongs to Karpenter again: no taint, and no label that ties it to the gang.
wait_until 50 "the machines are handed over" '
  (.items | length) == 3 and all(.items[]; all(.spec.taints[]?; .key != "karpenter.sh/claimed-by"))' get nodes -l "$test_nodes"
wait_for_count 0 get nodeclaims -l "$selector"
wait_for_count 3 get nodeclaims -l "$test_nodes"
