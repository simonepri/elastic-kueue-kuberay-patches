# Elastic Kueue & KubeRay Patches

[![CI](https://github.com/simonepri/elastic-kueue-kuberay-patches/actions/workflows/ci.yaml/badge.svg)](https://github.com/simonepri/elastic-kueue-kuberay-patches/actions/workflows/ci.yaml)
[![Release Please](https://github.com/simonepri/elastic-kueue-kuberay-patches/actions/workflows/release-please.yaml/badge.svg)](https://github.com/simonepri/elastic-kueue-kuberay-patches/actions/workflows/release-please.yaml)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](license)
<!-- renovate: datasource=github-releases depName=kubernetes-sigs/kueue -->
[![Tested on Kueue](https://img.shields.io/badge/tested%20on%20kueue-v0.21.2-blue)](https://github.com/kubernetes-sigs/kueue/releases/tag/v0.21.2)
<!-- renovate: datasource=github-releases depName=ray-project/kuberay -->
[![Tested on KubeRay](https://img.shields.io/badge/tested%20on%20kuberay-v1.8.0-blue)](https://github.com/ray-project/kuberay/releases/tag/v1.8.0)
<!-- renovate: datasource=github-releases depName=kubernetes-sigs/karpenter -->
[![Tested on Karpenter](https://img.shields.io/badge/tested%20on%20karpenter-v1.16.0-blue)](https://github.com/kubernetes-sigs/karpenter/releases/tag/v1.16.0)
<!-- renovate: datasource=github-releases depName=interlink-hq/interLink -->
[![Tested on interLink](https://img.shields.io/badge/tested%20on%20interlink-0.6.4-blue)](https://github.com/interlink-hq/interLink/releases/tag/v0.6.4)
<!-- renovate: datasource=github-releases depName=ray-project/ray -->
[![Tested on Ray](https://img.shields.io/badge/tested%20on%20ray-2.61.0-blue)](https://github.com/ray-project/ray/releases/tag/ray-2.61.0)

Production patchsets for running multi-tenant, elastic [Ray](https://github.com/ray-project/ray) clusters on Kubernetes with [Kueue](https://github.com/kubernetes-sigs/kueue), [KubeRay](https://github.com/ray-project/kuberay), and [Karpenter](https://github.com/kubernetes-sigs/karpenter).

---

## Architecture Overview

### Upstream Behavior vs. Patched Collaborative Model

In vanilla upstream Kubernetes, Kueue, KubeRay, and Karpenter operate as separate control loops without elastic coordination:

1. **Default Preemption**: By default, upstream Kueue evicts entire Ray clusters when quota is contended. Upstream's alpha `PartialPreemption` covers only a single non-TAS PodSet, does not shrink multi-host Ray worker groups in whole-replica steps, lets shrunk RayJobs lose `PodsReady`, does not hold regrowth while a preemptor is waiting, evicts a workload whole until it first reaches `PodsReady`, never lets a running job opt in, and takes Ray worker floors only from an annotation fixed at creation.
2. **Quota Starvation & Scale-Up Racing**: KubeRay creates worker pods directly based on autoscaler requests without verifying ClusterQueue quota, causing unplaceable pending pods.
3. **Capacity Provisioning Gaps**: Kueue lacks native JIT node reservation for Karpenter; cold-start gangs stall, newly provisioned nodes risk being stolen by unmanaged pods, and workloads fail to fall back to secondary flavors.

With this patchset applied, the controllers collaborate dynamically:

```mermaid
flowchart TD
    subgraph Kueue ["Kueue (Patched)"]
        K1["1. Karpenter Admission Check<br>• Provisions NodeClaims sized with DaemonSet overhead<br>• Sets anti-theft taints karpenter.sh/claimed-by<br>• Buys only the machines a growth adds"]
        K2["2. Partial Preemption Extensions<br>• Extends KEP-975 to TAS, multi-PodSet & whole-replica steps<br>• Keeps Ray head alive & shrunk Ray jobs PodsReady<br>• Holds regrowth probes while preemptor waits<br>• Shrinks before first PodsReady & accepts a running job's opt-in<br>• Ray worker floors follow minReplicas"]
        K3["3. Greedy Flavor Fill<br>• Splits scale-up across ResourceFlavors on refusal notes<br>• Proposes ordered flavor fills without mutating scheduler inputs"]
    end

    subgraph KubeRay ["KubeRay (Patched)"]
        KR1["ScaleGate Reconciler<br>• Clamps maxReplicas to ClusterQueue quota limit<br>• Creates worker pods in concurrent exponential batches"]
    end

    subgraph RayCore ["Ray (Patched)"]
        RC1["GCS Syncer & Agent Stability<br>• Prunes dead nodes on reconnect to stop broadcast storms<br>• Exponential backoff + jitter on reconnect<br>• Jittered reporter agent intervals<br>• Proxied State API / agent communication"]
    end

    Kueue <-->|"Workload slices & PodSet updates"| KubeRay
    KubeRay -->|"Supervises"| RayCore
```

---

## Patch Catalog

Every patch is atomic, self-contained, and tested. In each patch file, production code changes appear first, followed strictly by accompanying unit and integration tests.

### 1. Ray
Patches 0001 to 0006 address cluster stability in high-churn and multi-region environments. Patches 0007 to 0009 let Ray Data jobs hold and request only the workers they have work for.

| # | Patch File | Severity | Upstream Problem / Failure Mode | Solution | Validating Tests |
| :-: | :--- | :---: | :--- | :--- | :--- |
| **0001** | [`0001-fix-prune-dead-nodes-from-raylet-syncer-to-prevent-reconnect-broadcast-storms.patch`](patches/ray/0001-fix-prune-dead-nodes-from-raylet-syncer-to-prevent-reconnect-broadcast-storms.patch) | **P0 (Critical)** | Reconnecting raylet resends its full historical cluster view. GCS logs errors and rebroadcasts stale nodes to the entire fleet, causing connection storms and cluster collapse. | Implements `RemoveNode` in `RaySyncer` and `SetDeadNodeFilter` in GCS server to drop dead node updates immediately. | `src/ray/ray_syncer/tests/ray_syncer_test.cc`, `src/ray/raylet/tests/node_manager_test.cc` |
| **0002** | [`0002-fix-add-exponential-backoff-and-jitter-to-syncer-reconnect-to-prevent-thundering-herd-storms.patch`](patches/ray/0002-fix-add-exponential-backoff-and-jitter-to-syncer-reconnect-to-prevent-thundering-herd-storms.patch) | **P1 (High)** | Raylet syncer reconnects to GCS on a fixed 2.0 s timer without jitter. Hundreds of nodes losing GCS simultaneously hit in lockstep, creating a thundering-herd reconnect storm. | Adds exponential backoff with full randomized jitter between base (2 s) and max (60 s). | `src/ray/ray_syncer/tests/ray_syncer_test.cc` |
| **0003** | [`0003-fix-route-http-state-api-and-agent-calls-through-connect-proxy-to-reach-isolated-workers.patch`](patches/ray/0003-fix-route-http-state-api-and-agent-calls-through-connect-proxy-to-reach-isolated-workers.patch) | **P1 (High)** | When `RAY_grpc_enable_http_proxy` is set, gRPC connects through the proxy, but HTTP State API and job agent calls connect directly, failing for workers reachable only via HTTP CONNECT proxy. | Implements `NodeAgentConnector` in dashboard agent to route HTTP calls through the CONNECT proxy. | `python/ray/dashboard/tests/test_node_agent_proxy.py` |
| **0004** | [`0004-fix-jitter-reporter-agent-snapshot-interval-to-prevent-periodic-telemetry-spikes.patch`](patches/ray/0004-fix-jitter-reporter-agent-snapshot-interval-to-prevent-periodic-telemetry-spikes.patch) | **P2 (Medium)** | Dashboard reporter agents report node metrics every fixed 5 s, causing fleet-wide synchronized CPU and network telemetry spikes on GCS. | Adds random initial phase delay and $\pm 20\%$ randomized interval jitter. | `python/ray/dashboard/tests/test_reporter_interval_jitter.py` |
| **0005** | [`0005-fix-keep-instance-on-new-ray-node-when-raylet-restarts-in-place-to-prevent-terminating-healthy-worker.patch`](patches/ray/0005-fix-keep-instance-on-new-ray-node-when-raylet-restarts-in-place-to-prevent-terminating-healthy-worker.patch) | **P1 (High)** | When a worker raylet restarts inside the same pod, autoscaler v2 creates a second instance for that pod, counts one worker too many, exceeds `max_workers` and terminates the healthy restarted pod. | Moves the existing instance to the new Ray node once the old one is dead or gone, and creates no second instance. | `python/ray/autoscaler/v2/tests/test_reconciler.py` |
| **0006** | [`0006-fix-skip-cloud-metadata-probes-when-usage-stats-are-disabled.patch`](patches/ray/0006-fix-skip-cloud-metadata-probes-when-usage-stats-are-disabled.patch) | **P2 (Medium)** | The usage stats dashboard module queries the Azure, GCP, and AWS instance metadata endpoints on every head start, even with `RAY_USAGE_STATS_ENABLED=0`, and discards the result. Clusters that block pod access to instance metadata see denied connections and security alerts. | Collects the cluster config only after confirming usage reporting is enabled. Upstream: ray-project/ray#69309. | `python/ray/tests/unit/test_usage_stats_passive_gcs.py` |
| **0007** | [`0007-fix-attach-label-selectors-and-cap-ray-data-cluster-autoscaling-requests.patch`](patches/ray/0007-fix-attach-label-selectors-and-cap-ray-data-cluster-autoscaling-requests.patch) | **P1 (High)** | Ray Data's cluster autoscaler sends its requests without label selectors and with one bundle more than an actor pool's maximum size, which starts nodes of the wrong type or nodes nobody uses, and requests for an actor stage with `fallback_strategy` name only the first entry so a sold-out first type stalls. | Each bundle carries the label selector of the operator it is for, and the bundle count of an actor pool never exceeds its maximum size. Actor pools with `fallback_strategy` advance unplaced pending requests in cyclic order across open entries while keeping actors with a node (including those running `__init__`) on their own entry (`AutoscalingConfig.request_fallback_after_s`, default `600.0`; `AutoscalingConfig.request_fallback_retry_s`, default `1200.0`, capped at 6x). | `python/ray/data/tests/unit/test_request_fallback.py`, `python/ray/data/tests/test_rate_based_cluster_autoscaler.py`, `python/ray/data/tests/test_rate_based_cluster_autoscaler_e2e.py`, `python/ray/data/tests/test_rate_based_cluster_autoscaler_fallback_e2e.py` |
| **0008** | [`0008-feat-let-ray-data-actor-pools-scale-to-zero-workers.patch`](patches/ray/0008-feat-let-ray-data-actor-pools-scale-to-zero-workers.patch) | **Feat: P1 (High)** | `ActorPoolStrategy` rejects `min_size=0`, so every actor pool holds a worker from the start of a job, even when no data reaches the pool. | `ActorPoolStrategy(min_size=0)` starts workers when the first block waits for them, releases all of them after an idle timeout, and requests no cluster resources while idle at zero. | `python/ray/data/tests/test_actor_pool_zero_scale.py`, `python/ray/data/tests/test_rate_based_cluster_autoscaler.py` |
| **0009** | [`0009-feat-pass-blocks-that-need-no-work-through-ray-data-actor-pools.patch`](patches/ray/0009-feat-pass-blocks-that-need-no-work-through-ray-data-actor-pools.patch) | **Feat: P1 (High)** | A block that needs no work in an actor pool still has to reach a worker, so a pool at zero starts workers for nothing. | `map_batches(pass_through_fn=...)` forwards blocks that need no work to the next operator while the pool has no worker. | `python/ray/data/tests/test_actor_pool_pass_through.py` |

---

### 2. KubeRay Operator

| # | Patch File | Kind & Severity | Upstream Problem / Failure Mode | Solution | Validating Tests |
| :-: | :--- | :---: | :--- | :--- | :--- |
| **0001** | [`0001-fix-create-raycluster-worker-pods-in-concurrent-batches-to-prevent-reconciler-timeouts.patch`](patches/kuberay/0001-fix-create-raycluster-worker-pods-in-concurrent-batches-to-prevent-reconciler-timeouts.patch) | **Fix: P1 (High)** | `reconcilePods` creates missing worker pods 1-by-1 sequentially. Scaling groups with 100+ pods takes minutes and exceeds controller reconciliation timeouts. | Replaces sequential creation with concurrent batch creation in slow-start increments (1, 2, 4, 8...). | `ray-operator/controllers/ray/slow_start_batch_unit_test.go` |
| **0002** | [`0002-feat-clamp-raycluster-worker-scale-up-to-kueue-clusterqueue-quota.patch`](patches/kuberay/0002-feat-clamp-raycluster-worker-scale-up-to-kueue-clusterqueue-quota.patch) | **Feat: P0 (Essential)** | Ray autoscaler requests scale-up beyond ClusterQueue quota and cohort limits, resulting in stuck pending pods and quota starvation for other tenants. | ScaleGate reconciler inspects Kueue ClusterQueue quota and borrowing limits, clamping `maxReplicas` to available quota before pod creation. Upstream `scaleStrategy.scaleGate` is a different mechanism for autoscaler fallback. | `ray-operator/controllers/ray/scalegate_controller_unit_test.go` |

---

### 3. Kueue

#### Part 1: Bug Fixes (Ordered by Severity)
| # | Patch File | Severity | Upstream Problem / Failure Mode | Solution | Validating Tests |
| :-: | :--- | :---: | :--- | :--- | :--- |
| **0000** | [`0000-fix-20006-release-topology-capacity-when-elastic-jobs-shrink.patch`](patches/kueue/0000-fix-20006-release-topology-capacity-when-elastic-jobs-shrink.patch) | **Backport (P0)** | An elastic job that shrinks keeps the topology domains of the pods that left, so machines that disappear count as failures of the job and can stop it. | Backports [PR #20006](https://github.com/kubernetes-sigs/kueue/pull/20006): partial preemption shrinks PodSets with a topology assignment, and the ungater trims the assignment once the pods are gone. Gates: `ElasticJobsViaWorkloadSlicesWithTAS`. | `pkg/controller/tas/topology_ungater_test.go`, `test/integration/singlecluster/controller/jobs/job/job_controller_partial_preemption_test.go` |
| **0000** | [`0000-fix-20397-gate-pods-of-elastic-jobs-that-start-with-zero-replicas.patch`](patches/kueue/0000-fix-20397-gate-pods-of-elastic-jobs-that-start-with-zero-replicas.patch) | **Backport (P1)** | A group that starts with zero pods gets no topology gate, so pods of a later slice start without waiting for their domains. | Backports [PR #20397](https://github.com/kubernetes-sigs/kueue/pull/20397). Gates: `ElasticJobsViaWorkloadSlicesWithTAS`. | `test/integration/singlecluster/tas/tas_zero_count_group_test.go` |
| **0000** | [`0000-fix-21352-keep-the-old-slice-until-its-replacement-is-admitted.patch`](patches/kueue/0000-fix-21352-keep-the-old-slice-until-its-replacement-is-admitted.patch) | **Backport (P0)** | Kueue finishes the running slice as soon as a larger one reserves quota, so a growth whose machines never arrive stops the whole job. | Backports [PR #21352](https://github.com/kubernetes-sigs/kueue/pull/21352): the running slice stays admitted until the larger one is, and a failed growth gives back its quota and retries. Gates: `ElasticJobsViaWorkloadSlicesReplaceAtAdmission`. | `pkg/workloadslicing/workloadslicing_test.go` |
| **0001** | [`0001-fix-keep-initial-workload-minimums-valid-during-scaling.patch`](patches/kueue/0001-fix-keep-initial-workload-minimums-valid-during-scaling.patch) | **Fix: P0 (Critical)** | An initial pending slice retains stale `minCount` values when the job changes size, and a previously admitted slice awaiting readmission can shrink below its minimum. Upstream [PR #19376](https://github.com/kubernetes-sigs/kueue/pull/19376) handles admitted and replacement scale-down. | Synchronizes first-admission minimums with the job and caps readmission minimums at the new count. Gates: `ElasticJobsViaWorkloadSlicesMinCountSync`. | `pkg/workloadslicing/workloadslicing_test.go`, `test/integration/singlecluster/controller/jobs/raycluster/raycluster_controller_partial_scaleup_test.go` |
| **0002** | [`0002-fix-round-multi-host-worker-group-scale-up-to-whole-replica-steps-to-prevent-fractional-grants.patch`](patches/kueue/0002-fix-round-multi-host-worker-group-scale-up-to-whole-replica-steps-to-prevent-fractional-grants.patch) | **P1 (High)** | Multi-host Ray worker groups require whole replicas of `numOfHosts` pods. Partial admission can grant fractional pods (e.g. 5 pods for 2-host replicas), leading to unmatched pods and recreation loops. | Enforces whole-replica increments (`step = numOfHosts`) in scheduler reduction and ungates whole replica groups. Gates: `ElasticJobsViaWorkloadSlicesWholeReplicaSteps`. | `pkg/scheduler/flavorassigner/podset_reducer_test.go`, `pkg/controller/elasticjobs/elastic_job_ungater_test.go` |
| **0003** | [`0003-fix-restamp-slice-and-podset-annotations-when-reapplying-ray-manifests-to-prevent-worker-gating.patch`](patches/kueue/0003-fix-restamp-slice-and-podset-annotations-when-reapplying-ray-manifests-to-prevent-worker-gating.patch) | **P1 (High)** | Re-applying a Ray manifest with `kubectl apply` replaces `workerGroupSpecs` and strips slice annotations, leaving subsequent worker pods gated indefinitely. | RayCluster defaulting webhook re-stamps PodSet label and slice name annotations from the active Workload upon update. Gates: `ElasticJobsViaWorkloadSlicesRayTemplateRestamp`. | `pkg/controller/jobs/raycluster/elastic_template_restamp_test.go` |
| **0004** | Upstreamed | **P2 (Medium)** | Running Deployments could not update queue or priority labels. | Upstream permits [queue changes](https://github.com/kubernetes-sigs/kueue/pull/17575) and [priority changes](https://github.com/kubernetes-sigs/kueue/pull/18287). | Upstream Deployment webhook tests |
| **0018** | [`0018-fix-allow-unconstrained-and-preferred-topology-requests-to-match-non-tas-flavors.patch`](patches/kueue/0018-fix-allow-unconstrained-and-preferred-topology-requests-to-match-non-tas-flavors.patch) | **P1 (High)** | Workloads requesting unconstrained topology or preferred topology levels are rejected against non-TAS resource flavors, preventing admission onto non-topology capacity. | Permits non-TAS flavors when PodSets lack required topology constraints and spreading rules. Gates: `TASNonTASFlavorFallback`. | `pkg/scheduler/flavorassigner/flavorassigner_test.go` |
| **0022** | [`0022-fix-ignore-podsready-state-from-previous-admission.patch`](patches/kueue/0022-fix-ignore-podsready-state-from-previous-admission.patch) | **P1 (High)** | Preempted Jobs re-admitted within seconds retain a stale `PodsReady=False/WaitForRecovery` condition from teardown and are evicted at `recoveryTimeout` while new pods are still starting. | Behind the default-off `WaitForPodsReadyIgnorePreviousAdmission` Alpha gate, ignore `PodsReady` conditions at or before the current `Admitted` transition (including in `hasReachedPodsReady`, so a re-admitted Ray workload is not partially preempted until it is ready again), atomically reset `PodsReady` to `WaitForStart` on quota release, and suppress `WaitForRecovery` while `Evicted=True`. | `pkg/workload/pods_ready_staleness_test.go`, `pkg/controller/core/workload_controller_podsready_staleness_test.go`, `pkg/controller/jobframework/reconciler_podsready_staleness_test.go`, `test/integration/singlecluster/controller/jobs/job/job_podsready_previous_admission_test.go` |
| **0023** | [`0023-fix-reset-requeue-state-after-sustained-podsready.patch`](patches/kueue/0023-fix-reset-requeue-state-after-sustained-podsready.patch) | **P1 (High)** | `requeueState.count` accumulates over a Workload's lifetime and is only cleared on deactivation, so any finite `backoffLimitCount` eventually deactivates long-running workloads after recovered incidents. | Behind the default-off `ResetRequeueStateOnPodsReady` Alpha gate, port [upstream PR #17520](https://github.com/kubernetes-sigs/kueue/pull/17520) to clear `requeueState` once `PodsReady=True` holds for the resolved `waitForPodsReady` timeout. | `pkg/controller/core/workload_controller_requeue_state_reset_test.go`, `test/integration/singlecluster/scheduler/podsready/scheduler_test.go` |
| **0024** | [`0024-fix-rescan-flavors-when-resumed-scan-ends-in-nofit.patch`](patches/kueue/0024-fix-rescan-flavors-when-resumed-scan-ends-in-nofit.patch) | **P1 (High)** | With `FlavorFungibilityPreserveScanProgress`, a workload that skips its first flavor (waiting in `DeferredFit` for residual TAS Pods, or in `Preempt` mode) probes only remaining flavors on the next cycle; if those fail (e.g., mismatching affinity or zero-quota flavors), the resumed scan ends in `NoFit`, dropping `DeferredFit` capacity bookings (causing victim re-admission churn), skipping preemption on the first flavor, and reporting misleading `ExceedsMaxQuota`/`NoMatchingFlavor` reasons (`kubernetes-sigs/kueue#20868`). | Behind Alpha gate `FlavorFungibilityRescanOnNoFit`, rescans all flavors once from scratch in the same cycle when a resumed scan ends in `NoFit` (excluding greedy-split refusals), preserving `DeferredFit` capacity bookings, preempting on the first flavor when preemptible, and reporting full-scan `QuotaReserved` reasons and messages. | `pkg/scheduler/scheduler_flavor_scan_rescan_test.go`, `test/integration/singlecluster/tas/tas_flavor_scan_rescan_test.go` |
| **0025** | [`0025-fix-defer-job-template-restore-until-pods-stop.patch`](patches/kueue/0025-fix-defer-job-template-restore-until-pods-stop.patch) | **P1 (High)** | Kubernetes 1.36 rejects restored Job scheduling directives while Pods are active, causing eviction retries and leaving stale admission placement until restoration succeeds. | Behind the default-off `DeferJobTemplateRestore` Alpha gate, port [upstream PR #18005](https://github.com/kubernetes-sigs/kueue/pull/18005) and wait for the Job status before restoring and restarting. | `pkg/controller/jobs/job/deferred_restore_test.go`, `pkg/controller/jobs/job/job_controller_test.go`, `test/integration/singlecluster/controller/jobs/job/job_controller_test.go` |
| **0026** | [`0026-fix-restore-jobset-child-templates-before-readmission.patch`](patches/kueue/0026-fix-restore-jobset-child-templates-before-readmission.patch) | **P1 (High)** | JobSet child Jobs can retain node selectors and tolerations from a prior admission when resumed on a different flavor. | Behind the default-off `RestoreJobSetChildTemplates` Alpha gate, restore owned child Job templates before resuming the JobSet. | `pkg/controller/jobs/jobset/deferred_restore_test.go`, `tests/e2e/jobset-restore/chainsaw-test.yaml` |
| **0027** | [`0027-fix-park-residual-pod-waits-until-an-event-arrives.patch`](patches/kueue/0027-fix-park-residual-pod-waits-until-an-event-arrives.patch) | **P1 (High)** | A workload in `DeferredFit` waiting for bound Pods of released TAS reservations to terminate or be deleted is requeued immediately every cycle, causing the scheduler to busy-loop at ~100 cycles/s (`kubernetes-sigs/kueue#20299`). | Behind the default-off `ParkResidualWaitUntilEvent` Alpha gate (requires `TASResidualPodAccounting` and only matters together with `FlavorFungibilityRescanOnNoFit`), keep the waiter as the sticky ClusterQueue head while parking it (and no-op-cycle skipped siblings) in `QueueManager.Heads` (including under AdmissionFairSharing) until a throttled Pod-freed `WakeParked()`, requeuer run, workload/LocalQueue/AFS heap change, lock-safe `BroadcastWithLock()`, or 2 s safety-net recheck wakes it. | `pkg/cache/queue/residual_wait_parking_test.go`, `pkg/scheduler/scheduler_residual_wait_parking_test.go`, `pkg/controller/tas/pod_usage_controller_test.go`, `pkg/features/kube_features_test.go`, `test/integration/singlecluster/tas/tas_residual_wait_parking_test.go` |

#### Part 2: Features (Ordered by Architectural Layer)
| # | Patch File | Layer & Priority | Upstream Problem / Feature Role | Solution | Validating Tests |
| :-: | :--- | :---: | :--- | :--- | :--- |
| **0005** | [`0005-feat-add-karpenter-admission-check-to-provision-nodeclaims-for-admitted-workloads.patch`](patches/kueue/0005-feat-add-karpenter-admission-check-to-provision-nodeclaims-for-admitted-workloads.patch) | **Infrastructure (P0)** | Workloads stall waiting for reactive autoscaling, other pods can take the machines that arrive, and job templates that carry the placement of one slice misplace the pods of the next. | An admission check buys NodeClaims for the assigned flavor, packed by the machine size the NodePool states. A growth buys only what the running slice does not cover, and a failed growth removes only its own machines. All slices of a job share one `karpenter.sh/claimed-by` value, gated pods get the toleration when they are released, and a machine returns to Karpenter once its pods run or after 15 minutes. Only node selectors and required node affinity restrict the purchase. Gates: `KarpenterAdmissionCheck`. | `pkg/controller/admissionchecks/karpenter/controller_test.go`, `pkg/controller/admissionchecks/karpenter/growth_test.go`, `pkg/controller/jobframework/karpenter_placement_test.go` |
| **0008** | [`0008-feat-inject-flavor-nodeselectors-and-tolerations-onto-pods-before-ungating.patch`](patches/kueue/0008-feat-inject-flavor-nodeselectors-and-tolerations-onto-pods-before-ungating.patch) | **Placement (P0)** | Moving an elastic PodSet across flavors mutates job templates, corrupting running workers. | Defer flavor placement to individual pods at ungate time without altering templates, and release the topology gate of an earlier flavor when the current one has no topology. Gates: `ElasticJobsViaWorkloadSlicesFlavorPlacement`. | `pkg/controller/elasticjobs/elastic_flavor_placement_test.go` |
| **0011** | [`0011-fix-charge-a-growing-topology-aware-job-once.patch`](patches/kueue/0011-fix-charge-a-growing-topology-aware-job-once.patch) | **Topology (P1)** | While a growth waits next to the running slice, topology capacity is charged for both, so a job on a full topology cannot grow elsewhere. | Counts the larger of the two slices per topology domain, as for quota. Gates: `ElasticJobsViaWorkloadSlicesWithTAS`. | `pkg/cache/scheduler/workload_slice_test.go`, `test/integration/singlecluster/tas/tas_elastic_mixed_flavors_test.go` |
| **0012** | [`0012-feat-retry-preemption-with-topology-aware-victim-selection-to-satisfy-tas-constraints.patch`](patches/kueue/0012-feat-retry-preemption-with-topology-aware-victim-selection-to-satisfy-tas-constraints.patch) | **Topology (P2)** | Quota freed by preemption may be scattered across topology domains, causing TAS assignment to fail and aborting preemption. | Retries preemption search to free contiguous topology blocks after ordinary fair sharing and its within-ClusterQueue fallback; each topology attempt also retains that fallback. Victims are evicted whole if partial shrinking cannot fit. In classical preemption, a victim of another ClusterQueue is taken only if its ClusterQueue, and each Cohort below the one it shares with the preemptor, keeps the nominal quota it borrowed in the resources needing preemption, or if the victim could not take its quota back by preempting within its own ClusterQueue, so two ClusterQueues cannot reclaim the same capacity from each other in turn. Gates: `TASPreemptionRetry`. It calculates reclaim stability from quota and policy without snapshot simulation, including the resources each victim frees and whether it can preempt while borrowing. | `pkg/scheduler/preemption/topology_retry_test.go`, `pkg/scheduler/preemption/topology_retry_stability_test.go`, `pkg/scheduler/preemption/topology_retry_borrow_loop_test.go`, `pkg/scheduler/preemption/topology_retry_differential_test.go`, `test/integration/singlecluster/tas/tas_preemption_topology_test.go`, `test/integration/singlecluster/tas/tas_cohort_reclaim_loop_test.go` |
| **0015** | [`0015-feat-split-scale-up-across-flavors-into-sub-group-podsets.patch`](patches/kueue/0015-feat-split-scale-up-across-flavors-into-sub-group-podsets.patch) | **Multi-Flavor (P2)** | Elastic growth is pinned to the flavor of the first pod; exhausted flavors stall scale-up even when other flavors have capacity. | Splits elastic worker groups into sub-group PodSets upon scheduler refusal, allowing independent flavor assignment across flavors, and extends Ray template restamping to `RayJob` updates. Gates: `ElasticJobsViaWorkloadSlicesFlavorSplit` (independent of `ElasticJobsViaWorkloadSlicesRayTemplateRestamp`, which is only needed to re-stamp annotations on full manifest re-applies). | `pkg/scheduler/flavorassigner/flavor_split_test.go`, `pkg/workloadslicing/flavor_split_test.go` |
| **0016** | [`0016-feat-fill-flavors-in-order-when-splitting-elastic-scale-up.patch`](patches/kueue/0016-feat-fill-flavors-in-order-when-splitting-elastic-scale-up.patch) | **Multi-Flavor (P2)** | Elastic scale-up probes leave quota on earlier flavors unused when the full count only fits on later flavors. | Refusal-driven greedy fill: scheduler emits refusal notes on primary flavor, allowing scale-up to spill onto secondary flavors in priority order. | `pkg/scheduler/flavorassigner/greedy_split_test.go`, `pkg/workloadslicing/greedy_split_test.go` |
| **0017** | [`0017-feat-simulate-job-and-workload-admission-via-visibility-subresource.patch`](patches/kueue/0017-feat-simulate-job-and-workload-admission-via-visibility-subresource.patch) | **Visibility (P1)** | External orchestrators and autoscalers cannot predict whether a proposed workload will be admitted without mutating cluster state. | Implements `/simulate` dry-run admission subresource on LocalQueues behind `PreSubmissionSimulator` feature gate. | `pkg/visibility/storage/simulate_test.go`, `pkg/visibility/visibility_test.go` |
| **0028** | [`0028-feat-extend-partial-preemption-to-tas-several-podsets-and-whole-replica-steps.patch`](patches/kueue/0028-feat-extend-partial-preemption-to-tas-several-podsets-and-whole-replica-steps.patch) | **Preemption (P1)** | Upstream `PartialPreemption` handles only a single non-TAS PodSet in single-pod steps without timeout escalation, in-flight ordering, or residual-wait tracking. | Behind Alpha gate `PartialPreemptionExtensions` (requires `PartialPreemption`, `ElasticJobsViaWorkloadSlices`, and `ReclaimablePods`), plans partial preemption across TAS PodSets, several shrinkable PodSets, and whole-replica steps, with 5 m timeout escalation, in-flight ordering, preemptor/timestamp annotations, and native residual-wait support. | `pkg/features/kube_features_test.go`, `pkg/workload/partial_preemption_extensions_test.go`, `pkg/scheduler/preemption/partial_preemption_multi_test.go`, `pkg/scheduler/preemption/partial_plan_property_test.go`, `pkg/scheduler/preemption/partial_preemption_ordering_test.go`, `pkg/scheduler/preemption/partial_preemption_tas_test.go`, `pkg/scheduler/preemption/flavor_split_test.go`, `pkg/scheduler/scheduler_partial_preemption_tas_test.go`, `test/integration/singlecluster/scheduler/partial_preemption_extensions_test.go`, `test/integration/singlecluster/tas/tas_partial_preemption_test.go` |
| **0029** | [`0029-feat-shrink-multi-host-ray-worker-groups-in-whole-replicas-and-keep-shrunk-ray-jobs-ready.patch`](patches/kueue/0029-feat-shrink-multi-host-ray-worker-groups-in-whole-replicas-and-keep-shrunk-ray-jobs-ready.patch) | **Preemption (P1)** | Multi-host Ray worker groups can lose fractional replicas during partial preemption, and shrunk RayJobs drop `PodsReady` and risk recovery-timeout eviction. | Behind `PartialPreemptionExtensions`, evicts multi-host Ray worker pods in whole-replica steps, accepts multi-host floors on `RayCluster` and `RayJob` only when they are multiples of `numOfHosts` and the whole replica step gates (`ElasticJobsViaWorkloadSlicesWholeReplicaSteps`, `ElasticJobsViaWorkloadSlicesWithPartialReplicaScaleUp`) record the step on the Workload (`RayService` keeps the upstream rule), and counts a shrunk `RayCluster` or `RayJob` as `PodsReady` once its head and retained workers are ready, even when the upstream check does not. | `pkg/controller/jobs/raycluster/pods_to_reclaim_test.go`, `pkg/controller/jobs/raycluster/pods_ready_shrunk_test.go`, `pkg/controller/jobs/rayjob/pods_ready_shrunk_test.go`, `pkg/controller/jobs/rayservice/rayservice_controller_test.go`, `pkg/controller/jobs/rayservice/rayservice_webhook_test.go`, `test/integration/singlecluster/controller/jobs/raycluster/raycluster_controller_partial_preemption_extensions_test.go`, `test/integration/singlecluster/controller/jobs/rayjob/rayjob_controller_partial_preemption_ready_test.go` |
| **0030** | [`0030-feat-hold-regrowth-of-a-shrunk-workload-while-its-preemptor-waits.patch`](patches/kueue/0030-feat-hold-regrowth-of-a-shrunk-workload-while-its-preemptor-waits.patch) | **Preemption (P1)** | Scale-up probes from a shrunk workload can reclaim quota before its preemptor admits, and upstream probe names can collide after a shrink. | Behind `PartialPreemptionExtensions`, holds a replacement regrowth probe while its predecessor's shrink is pending or the recorded preemptor still waits for quota (at most the 5 m partial preemption timeout), retries it after each admission and every 5 s, names probes by predecessor UID, caps a probe's minCount at what the shrunk predecessor runs, and drops a pending probe once the job scales down to the admitted slice. | `pkg/scheduler/regrowth_hold_test.go`, `pkg/cache/queue/regrowth_hold_test.go`, `pkg/controller/jobframework/scale_up_probe_test.go`, `pkg/workloadslicing/regrowth_parity_test.go`, `test/integration/singlecluster/controller/jobs/raycluster/raycluster_controller_regrowth_hold_test.go` |
| **0031** | [`0031-feat-shrink-workloads-before-they-are-first-ready-and-let-running-jobs-opt-in-to-partial-preemption.patch`](patches/kueue/0031-feat-shrink-workloads-before-they-are-first-ready-and-let-running-jobs-opt-in-to-partial-preemption.patch) | **Preemption (P1)** | Upstream partial preemption evicts a Workload whole until it first reaches `PodsReady`, so a job still waiting for its nodes loses every pod to a preemptor it could have shrunk for, and it treats the `kueue.x-k8s.io/partial-preemption` opt-in as immutable, so a job created before partial preemption was enabled can never opt in. | Behind `PartialPreemptionExtensions`, shrinks an admitted Workload before its first `PodsReady` (evicted and MultiKueue worker Workloads stay excluded, and the `waitForPodsReady` start timeout still runs from admission), and accepts adding the opt-in to a running job while still rejecting its removal. | `pkg/workload/partial_preemption_extensions_test.go`, `pkg/controller/jobframework/partial_preemption_opt_in_test.go`, `pkg/controller/jobs/raycluster/pods_ready_shrunk_test.go`, `pkg/controller/jobs/rayjob/pods_ready_shrunk_test.go`, `test/integration/singlecluster/scheduler/podsready/partial_preemption_not_ready_test.go`, `test/integration/singlecluster/webhook/jobs/raycluster_partial_preemption_opt_in_webhook_test.go`, `test/integration/singlecluster/controller/jobs/raycluster/partial_preemption_opt_in_test.go`, `tests/e2e/chainsaw-test.yaml` |
| **0032** | [`0032-feat-derive-ray-worker-floors-from-minreplicas-and-keep-admitted-floors-in-sync.patch`](patches/kueue/0032-feat-derive-ray-worker-floors-from-minreplicas-and-keep-admitted-floors-in-sync.patch) | **Preemption (P1)** | Upstream gives a Ray worker group a partial-preemption floor only from a template annotation and never changes a Workload's floors after creation, so an opted-in Ray job without the annotation can shrink below `minReplicas`, and a `minReplicas` edit or a late opt-in never reaches the admitted Workload. | Behind `PartialPreemptionExtensions`, derives a missing worker floor for opted-in Ray jobs from `minReplicas` times `numOfHosts` (capped at the worker count, in whole replicas), keeps the floors of opted-in jobs' live Workloads in sync with the job across flavor-split entries, and lets the Workload webhook accept floor-only spec changes while a recorded `retainedCount` below a raised floor stays valid. | `pkg/controller/jobs/raycluster/partial_preemption_floors_test.go`, `pkg/controller/jobframework/partial_preemption_floors_test.go`, `pkg/webhooks/workload_partial_preemption_floors_test.go`, `test/integration/singlecluster/controller/jobs/raycluster/partial_preemption_floors_test.go`, `test/integration/singlecluster/webhook/core/workload_partial_preemption_floors_test.go`, `tests/e2e/chainsaw-test.yaml` |
| **0033** | [`0033-fix-resize-a-waiting-growth-when-the-job-changes-size.patch`](patches/kueue/0033-fix-resize-a-waiting-growth-when-the-job-changes-size.patch) | **Elasticity (P1)** | A growth that waits for its next attempt keeps its first size, so a job that changes size meanwhile buys the wrong machines or cannot shrink. | Resizes the waiting growth in place, or finishes it when the job no longer grows. Gates: `ElasticJobsViaWorkloadSlicesReplaceAtAdmission`. | `pkg/workloadslicing/waiting_growth_test.go` |

### Upgrading

Deployments that relied on the previously unconditional patch behavior must enable the corresponding opt-in gates: `ElasticJobsViaWorkloadSlicesMinCountSync`, `ElasticJobsViaWorkloadSlicesWholeReplicaSteps`, `ElasticJobsViaWorkloadSlicesRayTemplateRestamp`, `ElasticJobsViaWorkloadSlicesFlavorPlacement`, `TASPreemptionRetry`, and `TASNonTASFlavorFallback`. A deployment already using `ElasticJobsViaWorkloadSlicesFlavorSplit` must also enable `ElasticJobsViaWorkloadSlicesFlavorPlacement`; otherwise controller startup fails during feature-gate validation.

Enable `ElasticJobsViaWorkloadSlices` for minimum synchronization and Ray restamping; `ElasticJobsViaWorkloadSlicesWithPartialReplicaScaleUp` for whole-replica steps; `ElasticJobsViaWorkloadSlicesFlavorChangeFromZero` for flavor placement; and `TopologyAwareScheduling` for both TAS gates. Flavor split requires `ElasticJobsViaWorkloadSlicesFlavorChangeFromZero` and `ElasticJobsViaWorkloadSlicesFlavorPlacement`, but does not depend on `ElasticJobsViaWorkloadSlicesRayTemplateRestamp` in the feature registry: normal elastic scaling and flavor splitting still work without restamping, while full manifest re-applies (`kubectl apply`) of running `RayCluster`/`RayJob` objects degrade (pods created after a re-apply that strips `workerGroupSpecs` annotations stay gated). `PartialPreemptionExtensions` requires upstream `PartialPreemption`, `ElasticJobsViaWorkloadSlices`, and `ReclaimablePods`; `PreSubmissionSimulator` requires `VisibilityOnDemand`.

`ElasticJobsViaWorkloadSlicesRayTemplateRestamp` does nothing unless the `RayCluster`/`RayJob` `UPDATE` mutating webhook is registered. Helm registers it automatically when the gate is enabled; Kustomize deployments must include `config/components/webhook/ray-restamp`. Generated Karpenter RBAC is included in the manager role. Keep existing step and flavor-placement annotations on in-flight workloads while changing gates.

### Upgrading from Kueue patch version 3

- Remove `topologyName` from every ResourceFlavor whose machines the Karpenter check buys. The check no longer waits for nodes to register before topology placement, so such a flavor cannot admit onto new machines.
- Enable `ElasticJobsViaWorkloadSlicesWithTAS` and `ElasticJobsViaWorkloadSlicesReplaceAtAdmission`. The first rejects elastic jobs that require or prefer a topology, including updates to running ones, so change those jobs first.
- State `karpenter.k8s.aws/instance-gpu-count`, `instance-cpu` and `instance-memory` in the NodePool requirements, and `instance-local-nvme` when pods request ephemeral storage. Without them the check buys one machine per pod.
- Upgrade while no NodeClaim with the label `kueue.x-k8s.io/managed-by=kueue` exists, or while no elastic job that runs on such NodeClaims grows. Version 3 moved the NodeClaims of a running slice to its growth, so a growth that is pending during the upgrade and then fails would delete machines that run pods.
- NodeClaims only know hard requirements. The check ignores preferred node affinity and every pod affinity: they neither block nor steer a purchase, and the kube-scheduler applies them among the machines that exist.
- Before going back to an older version, or turning `ElasticJobsViaWorkloadSlicesReplaceAtAdmission` off, make sure no growth is pending: no unfinished Workload with the `kueue.x-k8s.io/workload-slice-replacement-for` annotation may lack the `Admitted` condition. Then remove the Karpenter check from the ClusterQueues. Do both at least 15 minutes after the last growth: version 3 does not hand over machines that an earlier slice bought, so Karpenter would keep them until that Workload is deleted.

### Migrating Kueue from v0.20.8 to v0.21.0

Review the [upstream v0.21.0 release notes](https://github.com/kubernetes-sigs/kueue/releases/tag/v0.21.0) for the complete migration and conditional actions.

- Replace `PartialWorkerPreemption` with upstream `PartialPreemption` plus `PartialPreemptionExtensions` (alongside `ElasticJobsViaWorkloadSlices` and `ReclaimablePods`). Workloads opt in via `kueue.x-k8s.io/partial-preemption: "true"`, at creation or later while running (removing it is rejected). Ray worker floors follow `minReplicas` unless a per-worker-template `kueue.x-k8s.io/podset-partial-preemption-min-retained-count` sets them; legacy `kueue.x-k8s.io/reclaim-target-counts` and `kueue.x-k8s.io/reclaim-min-counts` annotations are no longer read.
- Remove `MutableDeploymentQueue`: upstream now always allows Deployment queue and priority changes. Remove deleted upstream gates `ManagedJobsNamespaceSelectorAlwaysRespected`, `TASReplaceNodeDueToNotReadyOverFixedTime`, and, if configured, `MultiKueueManagerQuotaAutomation`.
- Before installing the new CRDs, migrate persisted objects with upstream's `hack/migrate-to-v1beta2.sh` and remove v1beta1 from Kueue CRDs' `status.storedVersions` after migration. Update v1beta1 clients and manifests to v1beta2.
- `FairSharingPreemptWithinClusterQueueFallback` is enabled by default and depends on `FairSharingVerifyFinalTargets`. If disabling `KueueDRAIntegration`, also disable `KueueDRAIntegrationPrioritizedList` and `KueueDRAIntegrationConsumableCapacity`; remove duplicate DRA mapping sources.
- Helm `managerConfig` accepts only `mode`, `structuredOverrides`, and `controllerManagerConfigYaml`. Existing valid YAML remains supported; inspect the rendered manager ConfigMap for defaults and follow the release notes when changing modes while reusing values.
- `RayClusterHeadPodReady` and `KubeRayServiceUsingTopLevelSuspend` are enabled by default; KubeRay v1.8.0 meets their minimum version. With elastic TAS enabled, new elastic Ray resources with required or preferred topology are rejected; unconstrained topology remains supported.
- Admission checks may write at most one `podSetUpdates` entry per PodSet; the existing Karpenter admission check already complies. Move PriorityBoost from its annotation to `spec.priorityBoost` if used, and update log queries for renamed keys and per-object messages moved to verbosity 3.
- If using MultiKueue ClusterProfile, update its CRD and provider status fields; also review the release notes' conditional actions for LeaderWorkerSet, pod group validation, and device resource allocation.

---

### 4. InterLink Virtual Kubelet

| # | Patch File | Kind & Severity | Upstream Problem / Failure Mode | Solution | Validating Tests |
| :-: | :--- | :--- | :--- | :--- | :--- |
| **0003** | [`0003-feat-forward-image-pull-secrets-to-plugin-in-create-request.patch`](patches/interlink/0003-feat-forward-image-pull-secrets-to-plugin-in-create-request.patch) | **Feat: P1 (High)** | Image pull secrets are not forwarded in container create requests to remote providers. | Serializes and forwards pod imagePullSecrets in the provider create payload. | `pkg/virtualkubelet/execute_image_pull_secrets_test.go` |
| **0004** | [`0004-feat-resolve-downward-api-env-fieldrefs-for-node-topology-labels.patch`](patches/interlink/0004-feat-resolve-downward-api-env-fieldrefs-for-node-topology-labels.patch) | **Feat: P1 (High)** | Downward API environment variables referencing node labels and topology are unresolved. | Resolves downward API fieldRefs for node topology and labels before dispatching pods. | `pkg/virtualkubelet/execute_env_fieldref_test.go` |
| **0005** | [`0005-feat-report-remote-pod-ip-from-plugin-status-response.patch`](patches/interlink/0005-feat-report-remote-pod-ip-from-plugin-status-response.patch) | **Feat: P2 (Medium)** | Remote pod IP addresses reported by provider plugins are dropped from status. | Extracts remote pod IP from provider status response and populates PodStatus.PodIP. | `pkg/virtualkubelet/execute_pod_ip_test.go` |

---

## Development & Testing Workflow

This repository uses [`mise`](https://mise.jdx.dev) to manage dependencies and task automation. The upstream version for each released component lives in `patches/<component>/upstream.env`; the Karpenter version lives in `mise.toml`.

### Prerequisites
- Go 1.27+
- Docker or Colima
- `mise`

### Core Tasks

```bash
# Apply patches to upstreams
mise run patch:kueue
mise run patch:kuberay
mise run patch:interlink
mise run patch:ray
mise run patch                # Applies all patches

# Run unit and integration tests
mise run test:interlink       # Patched interLink unit tests
mise run test:kuberay         # Patched KubeRay unit tests (with race detector)
mise run test:ray             # Python tests of the Ray patches (the Ray wheel workflow runs the C++ ones)
mise run test:kueue           # Patched Kueue unit tests (with race detector; supports -- --shard K/N)
mise run test:kueue-integration # Patched Kueue Ginkgo integration suites against envtest (supports -- --shard K/N)
mise run test:checks          # Static RBAC and reservation bounds checks

# Build patched images
mise run build:kueue
mise run build:kuberay
mise run build:interlink
mise run build:ray
mise run build                # Builds all container images
```

---

## Feature Gates Reference

When deploying patched Kueue, enable the following feature gates in your `Configuration` or Helm `values.yaml`:

```yaml
controllerManager:
  featureGates:
    - name: ConcurrentAdmission
      enabled: true
    - name: ElasticJobsViaWorkloadSlices
      enabled: true
    - name: ElasticJobsViaWorkloadSlicesWithPartialReplicaScaleUp
      enabled: true
    - name: ElasticJobsViaWorkloadSlicesFlavorChangeFromZero
      enabled: true
    - name: ElasticJobsViaWorkloadSlicesMinCountSync
      enabled: true
    - name: ElasticJobsViaWorkloadSlicesWholeReplicaSteps
      enabled: true
    - name: ElasticJobsViaWorkloadSlicesRayTemplateRestamp
      enabled: true
    - name: ElasticJobsViaWorkloadSlicesFlavorPlacement
      enabled: true
    - name: ElasticJobsViaWorkloadSlicesFlavorSplit
      enabled: true
    - name: ElasticJobsViaWorkloadSlicesReplaceAtAdmission
      enabled: true
    - name: ElasticJobsViaWorkloadSlicesWithTAS
      enabled: true
    - name: FlavorFungibilityRescanOnNoFit
      enabled: true
    - name: ParkResidualWaitUntilEvent
      enabled: true
    - name: PartialPreemption
      enabled: true
    - name: PartialPreemptionExtensions
      enabled: true
    - name: ResetRequeueStateOnPodsReady
      enabled: true
    - name: ReclaimablePods
      enabled: true
    - name: TopologyAwareScheduling
      enabled: true
    - name: TASPreemptionRetry
      enabled: true
    - name: TASNonTASFlavorFallback
      enabled: true
    - name: KarpenterAdmissionCheck
      enabled: true
    - name: VisibilityOnDemand
      enabled: true
    - name: PreSubmissionSimulator
      enabled: true
    - name: WaitForPodsReadyIgnorePreviousAdmission
      enabled: true
```

---

## License

This repository is licensed under the Apache 2.0 License. See [LICENSE](license) for details.
