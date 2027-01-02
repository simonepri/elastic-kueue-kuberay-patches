# Meta

## Context

- **Governs patch development across Kueue, KubeRay, and Ray**: this document defines authoritative architectural invariants, patch engineering standards, diff conventions, and verification workflows for the `elastic-kueue-kuberay-patches` repository.
- **Pinned upstream versions**:
  - Kueue, KubeRay, Ray, and InterLink: `patches/<component>/upstream.env`
  - Karpenter: `mise.toml`

# Security & Confidentiality

## Principles

- **Withhold private corporate identity and colleague handles**: never mention internal organization names, private repositories, internal hostnames, cluster names, internal cloud accounts, or colleague GitHub handles anywhere in public repository code, patches, comments, git commit messages, or documentation.
- **Enforce upstream open-source attribution standards**: attribute upstream issues, PRs, and KEPs using public kubernetes-sigs or ray-project identifiers only.

# Patch Engineering

## Principles

- **Structure patches as atomic, independent units**: each patch must represent a single responsibility, bug fix, or feature extension that can compile and apply cleanly.
- **Order bug fixes strictly before features**: patches must be numerically sequenced such that bug fixes (`000X-fix-...`) precede feature extensions (`000X-feat-...`).
- **Enforce code-first diff layout**: every patch must place production code changes first, followed strictly by accompanying unit and integration tests (`*_test.go`, `test/**`). Human reviewers and tools must see functional implementations before test assertions.
- **Colocate patch extensions in dedicated patch-owned files**: place new structs, interfaces, constants, and helper functions in dedicated new files owned by the patch (e.g., `pkg/workload/partial_preemption.go`, `overhead.go`, `flavor_split.go`), and edit upstream files only at minimal hook and call sites.

## Decisions

- **Preserve upstream feature gate defaults**: vanilla Kueue and KubeRay behavior must remain unchanged when feature gates are left at upstream defaults; every custom behavior must sit behind explicit feature gates (`PartialPreemptionExtensions`, `ElasticJobsViaWorkloadSlicesFlavorSplit`, etc.).
- **Regenerate patches against a pristine checkout**: when editing a patch, re-apply the stack up to that patch, edit the code, verify tests, and regenerate the patch by diffing production code first followed by tests using git pathspecs (e.g. `git diff -- . ':(exclude)*_test.*' ':(exclude)test/**'` followed by `git diff -- '*_test.*' 'test/**'`).

# Architecture & Invariants

## Principles

- **Restrict admission status writes and release quota only after pods terminate**: only the Kueue scheduler sets `status.admission`, with one exception, the elastic ungater, which lowers `podSetAssignments[].count` and `resourceUsage` toward `partialPreemption.retainedCount` as the pods above it terminate (webhook-enforced: pending request only, proportional, never below retained); otherwise quota drops only when `status.reclaimablePods` grows after pods terminate or the workload is evicted.
- **Protect Ray head state during preemption**: partial preemption must shrink elastic worker groups down to `minReplicas` floor while keeping the Ray head pod alive and un-evicted.
- **Clamp worker pod creation at admission boundaries**: the KubeRay operator (via ScaleGate) must clamp worker pod creation to the currently admitted Workload counts, preventing un-admitted or unschedulable pod thrashing.
- **Isolate JIT provisioned capacity with anti-theft taints**: nodes provisioned by the Karpenter admission check must carry a `karpenter.sh/claimed-by` taint that all slices of the job share, until their pods run or the hand-over deadline passes, so unmanaged pods cannot take the capacity.
- **Keep topologies off flavors whose machines the Karpenter check buys**: topology placement needs existing nodes, so a flavor with a `topologyName` covers only machines that already run, and the check never picks zones or topology domains.
- **Keep the running slice until its growth is admitted**: a failed growth gives back only its own quota and machines; it must never stop pods of the admitted slice.

# Testing & Verification

## Principles

- **Verify full-stack integration with all components active**: end-to-end integration tests must run on a real cluster (Kind) with the patched Kueue controller manager, patched KubeRay operator, and the custom Ray container image built from the patched Ray wheel.
- **Require zero race conditions**: all Go unit tests for Kueue and KubeRay must pass with `-race` enabled.

## Decisions

- **Verify clean patch application before testing**: always verify that patches apply cleanly from scratch with `rm -rf third_party/<repo> && mise run patch:<repo>`.
- **Run static validation gates before pushing**: pass `mise run test:checks` before committing.
- **Write commit messages in problem-then-solution format**: commit subjects must follow unscoped conventional commits (`type: summary`); bodies must describe the problem in one paragraph and the solution in a second paragraph.
